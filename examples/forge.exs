for name <- ~w(player forge realm), do: Code.require_file("forge/#{name}.ex", __DIR__)

alias EntiaWorld.{Actor, World}
alias Ironvale.{Forge, Player, Realm}

dir = Path.join(System.tmp_dir!(), "ironvale-#{Base.url_encode64(:crypto.strong_rand_bytes(12))}")
opts = [id: "ironvale", path: Path.join(dir, "realm.redb"), projection: [:x, :y, :iron]]

try do
  {:ok, world} = EntiaWorld.create(Realm, opts)

  {winner, other} =
    try do
      {:ok, forge} = World.create_actor(world, Forge, id: 1, x: 16, y: 0)
      {:ok, ash} = World.create_actor(world, Player, id: "Ash", x: 15, y: 0)
      {:ok, kit} = World.create_actor(world, Player, id: "Kit", x: 17, y: 0)

      {:ok, [%{id: 1, iron: 1}]} =
        World.observe(world, as: ash, type: :forge, radius: 2, fields: [:iron])

      {:ok, %{changes: %{iron: 0}}} = Actor.simulate(forge, :craft, player_id: ash.id)
      nil = Actor.whereis(forge)

      orders =
        [ash, kit]
        |> Task.async_stream(
          fn player ->
            {Actor.command(forge, :craft, player_id: player.id), player.id}
          end,
          max_concurrency: 2,
          timeout: :infinity
        )
        |> Map.new(fn {:ok, order} -> order end)

      %{:ok => winner, {:error, :out_of_iron} => other} = orders
      {:ok, %{state: %{iron: 0}}} = Actor.reload(forge)
      {:ok, %{queued_messages: 1}} = EntiaDB.metrics(world.db)
      IO.puts("#{winner} claimed the last ingot. #{other} got :out_of_iron.")
      IO.puts("Closing the world with one delivery pending.")
      {winner, other}
    after
      EntiaWorld.close(world)
    end

  {:ok, reopened} = EntiaWorld.create(Realm, opts)

  try do
    {:ok, player} = World.get(reopened, {:player, winner})
    # Subscribe before reloading so a delivery during startup cannot be missed.
    {:ok, sub} = Actor.subscribe(player, fields: [:inventory])
    {:ok, current} = Actor.reload(player)

    if current.state.inventory == [] do
      receive do
        {:delta, id, _, [{:change, _, %{"inventory" => _}, _}]} when id == sub.id -> :ok
      after
        10_000 -> raise "The sword never arrived"
      end
    end

    {:ok, %{state: %{inventory: ["Dawnblade"]}}} = Actor.reload(player)
    {:ok, %{state: %{inventory: []}}} = World.get(reopened, {:player, other})
    {:ok, %{queued_messages: 0}} = EntiaDB.metrics(reopened.db)
    IO.puts("World reopened. #{winner} received Dawnblade. One sword, zero pending deliveries.")
  after
    EntiaWorld.close(reopened)
  end
after
  File.rm_rf!(dir)
end
