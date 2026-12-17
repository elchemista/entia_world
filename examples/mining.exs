Code.require_file("mining/load.exs", __DIR__)

alias EntiaWorld.{Actor, World}

count = System.argv() |> List.first("500") |> String.to_integer()

path =
  Path.join(System.tmp_dir!(), "ew-mining-#{Base.url_encode64(:crypto.strong_rand_bytes(12))}")

opts = [path: Path.join(path, "game.redb"), id: "demo", persistence: {:buffered, 25}]
{:ok, world} = EntiaWorld.create(Mining.Universe, opts)

try do
  {:ok, asteroid} =
    World.create_actor(world, Mining.Asteroid, id: 1, x: 32, incoming: count, ore: count * 2)

  fleets =
    for i <- 1..count do
      {:ok, fleet} = World.create_actor(world, Mining.Fleet, id: i)
      fleet
    end

  {:ok, sub} = EntiaDB.subscribe(world.db, {:events, "unloaded"})
  started = System.monotonic_time(:millisecond)

  fleets
  |> Task.async_stream(
    fn fleet ->
      Actor.start_mission(fleet, :mine, target: Actor.address(asteroid), duration: 30)
    end,
    max_concurrency: 32,
    timeout: :infinity
  )
  |> Enum.each(fn {:ok, :ok} -> :ok end)

  arrivals =
    for _ <- fleets do
      receive do
        {:delta, id, _, [{:event, "unloaded", %{"id" => fleet, "amount" => 2}}]}
        when id == sub.id ->
          {fleet, System.monotonic_time(:millisecond) - started}
      after
        15_000 -> raise "stalled mission #{inspect(EntiaDB.metrics(world.db))}"
      end
    end

  ^count = map_size(Map.new(arrivals))
  {:error, :not_found} = Actor.reload(asteroid)

  for fleet <- fleets do
    {:ok, %{state: %{stock: 2, cargo: 0, x: 0}, mission: nil}} = Actor.reload(fleet)
  end

  IO.inspect(%{
    fleets: count,
    ore_delivered: count * 2,
    elapsed_ms: elem(List.last(arrivals), 1),
    beam_mib: Float.round(:erlang.memory(:total) / 1_048_576, 2),
    ets_mib: Float.round(:erlang.memory(:ets) / 1_048_576, 2)
  })
after
  EntiaWorld.close(world)
  File.rm_rf!(path)
end
