alias EntiaWorld.{Actor, World}
count = System.argv() |> List.first("500") |> String.to_integer()
dir = Examples.tmp_dir!()

{:ok, world} =
  EntiaWorld.create(Woodland, path: Path.join(dir, "watch.redb"), persistence: {:buffered, 25})

# EntiaDB may notify both the actor and a cell about the same commit.
next_change = fn next_change, view ->
  receive do
    message ->
      case World.handle_watch(view, message) do
        :ignore -> next_change.(next_change, view)
        {:ok, next, []} -> next_change.(next_change, next)
        {:ok, next, changes} -> {next, changes}
      end
  after
    15_000 -> raise "View timed out"
  end
end

try do
  # Each scout has a separate route. One step crosses a cell boundary.
  routes =
    for i <- 1..count do
      {:ok, [from]} = World.populate(world, {4 * i, 0})
      {:ok, [to]} = World.populate(world, {4 * i + 1, 0})

      {:ok, scout} =
        World.create_actor(world, Woodland.Ranger, id: i, variant: :scout, x: i * 64)

      {scout, Actor.address(from), Actor.address(to)}
    end

  driver = self()

  walk = fn {scout, from, to} ->
    {:ok, view} = World.watch(world, as: scout, radius: 32, fields: [:x, :variant, :inventory])
    address = Actor.address(scout)
    2 = map_size(view.rows)
    true = Map.has_key?(view.rows, from)
    false = Map.has_key?(view.rows[address], :inventory)
    send(driver, {:ready, self()})

    receive do
      :walk -> :ok
    after
      30_000 -> raise "Start timed out"
    end

    x = scout.state.x + 16
    :ok = Actor.command(scout, :walk, x: x)
    {next, changes} = next_change.(next_change, view)
    3 = length(changes)
    true = {:left, from} in changes
    true = {:entered, Map.fetch!(next.rows, to)} in changes
    true = {:changed, address, %{id: scout.id, type: :ranger, x: x, variant: :scout}} in changes
    :ok = World.unwatch(next)
  end

  clients =
    Task.async(fn ->
      routes
      |> Task.async_stream(walk, max_concurrency: count, ordered: false, timeout: :infinity)
      |> Enum.each(fn {:ok, :ok} -> :ok end)
    end)

  # Wait for every view to open before allowing the first move.
  ready =
    for _ <- routes do
      receive do
        {:ready, pid} -> pid
      after
        30_000 -> raise "Opening views stalled"
      end
    end

  bytes = :erlang.memory(:total)
  started = System.monotonic_time(:millisecond)
  for pid <- ready, do: send(pid, :walk)
  :ok = Task.await(clients, 60_000)
  ms = System.monotonic_time(:millisecond) - started

  metrics = %{
    views: count,
    move_and_close_ms: ms,
    beam_mib_before_moves: Float.round(bytes / 1_048_576, 2)
  }

  IO.puts("Moving views  #{inspect(metrics)}")
after
  EntiaWorld.close(world)
  File.rm_rf!(dir)
end
