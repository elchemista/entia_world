Code.require_file("agent.ex", __DIR__)
Code.require_file("scene.ex", __DIR__)

alias EntiaWorld.{Actor, World}
count = System.argv() |> List.first("500") |> String.to_integer()
background = System.argv() |> Enum.at(1, "0") |> String.to_integer()
dir = Path.join(System.tmp_dir!(), "ew-#{Base.url_encode64(:crypto.strong_rand_bytes(12))}")

{:ok, world} =
  EntiaWorld.create(Bench.Scene,
    path: Path.join(dir, "agents.redb"),
    projection: if(System.get_env("EW_CACHE", "on") == "on", do: [:x, :y]),
    persistence: {:buffered, 25}
  )

sample = fn label ->
  workers = DynamicSupervisor.which_children(world.supervisor)
  stats = for {_, pid, _, _} <- workers, do: Process.info(pid, [:memory, :message_queue_len])
  mib = fn bytes -> Float.round(bytes / 1_048_576, 2) end
  {:ok, db} = EntiaDB.metrics(world.db)

  IO.inspect(
    %{
      beam_mib: mib.(:erlang.memory(:total)),
      ets_mib: mib.(:erlang.memory(:ets)),
      actor_mib: mib.(Enum.sum(for s <- stats, s, do: s[:memory])),
      active: length(workers),
      cached_cells: length(World.cached_cells(world)),
      pending: db.queued_messages,
      max_inbox: Enum.max([0 | for(s <- stats, s, do: s[:message_queue_len])])
    },
    label: label
  )
end

run = fn label, items, fun ->
  start = System.monotonic_time(:microsecond)

  times =
    items
    |> Task.async_stream(
      fn item ->
        {us, :ok} = :timer.tc(fun, [item])
        us
      end,
      max_concurrency: 32,
      timeout: :infinity,
      ordered: false
    )
    |> Enum.map(fn {:ok, us} -> us end)
    |> Enum.sort()

  ms = (System.monotonic_time(:microsecond) - start) / 1000

  IO.inspect(
    %{
      wall_ms: ms,
      p50_us: Enum.at(times, ceil(count * 0.50) - 1),
      p99_us: Enum.at(times, ceil(count * 0.99) - 1)
    },
    label: label
  )
end

try do
  for i <- 1..background//1 do
    {:ok, _} = World.create_actor(world, Bench.Agent, id: count + i, x: 100_000 + i, y: 100_000)
  end

  history = Enum.to_list(1..512)

  for id <- 1..count do
    {:ok, _} =
      World.create_actor(world, Bench.Agent,
        id: id,
        x: rem(id, 32),
        y: div(id, 32),
        history: history
      )
  end

  sync = fn ->
    if world.projection do
      {:ok, _} = World.sync_projection(world)
    end
  end

  sync.()
  sample.("created")

  observe = fn id ->
    {:ok, rows} = World.observe(world, as: {:agent, id}, fields: [:x, :y], radius: 5, limit: 32)
    true = length(rows) in 1..32
    false = Enum.any?(rows, &Map.has_key?(&1, :history))
    :ok
  end

  run.("observe", 1..count, observe)
  sample.("after observations")

  run.("move", 1..count, fn id ->
    {:ok, a} = World.get(world, {:agent, id})
    Actor.command(a, :move, x: a.state.x + 1)
  end)

  sync.()
  sample.("after moves")
  run.("observe after moves", 1..count, observe)
  # Take a second sample after the configured hibernation window.
  receive do
  after
    750 -> sample.("idle")
  end

  if background > 0 and world.projection do
    sync.()
    words = fn cache -> :ets.info(cache.table, :memory) end
    bytes = :erlang.system_info(:wordsize)
    views = EntiaWorld.Cells.list(world)
    cells = Enum.sum(for {_, view, _} <- views, do: words.(view))
    directory = :ets.info(world.cells.table, :memory)
    # Isolated comparison after all timed samples, using identical fields.
    {:ok, full} =
      EntiaDB.cache(world.db, world.selector, fields: world.projection, compressed: true)

    IO.inspect(
      %{
        background: background,
        cells: length(views),
        projected_bytes: (cells + directory) * bytes,
        whole_world_bytes: words.(full) * bytes
      },
      label: "ETS tables only"
    )

    EntiaDB.unsubscribe(full)
  end
after
  EntiaWorld.close(world)
  File.rm_rf!(dir)
end
