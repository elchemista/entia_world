alias Crypt.{Knight, Shrine, Skeleton}
alias EntiaWorld.{Actor, World}

shrine_x = System.argv() |> List.first("18") |> String.to_integer()
dir = Examples.tmp_dir!()
{:ok, world} = EntiaWorld.create(Crypt, path: Path.join(dir, "crypt.redb"))

try do
  {:ok, knight} = World.create_actor(world, Knight, id: "Ada", x: 14)
  {:ok, skeleton} = World.create_actor(world, Skeleton, id: "Bones", x: 15)
  target = Actor.address(skeleton)
  {:ok, health} = Actor.subscribe(skeleton, fields: [:hp])
  {:ok, rewards} = Actor.subscribe(knight, fields: [:xp])

  :ok = Actor.command(knight, :strike, target: target)

  # Let the first hit land before placing the shrine.
  receive do
    {:delta, ref, _, [{:change, _, %{"hp" => hp}, _}]} when ref == health.id ->
      IO.puts("First strike    Skeleton has #{hp} HP left")
  after
    5_000 -> raise "The first strike never landed"
  end

  {:ok, shrine} = World.create_actor(world, Shrine, id: "Dawn", x: shrine_x)
  {:ok, effects} = World.effects(skeleton)
  nil = Actor.whereis(shrine)

  IO.puts(
    "Shrine at x=#{shrine_x}  Effects on skeleton: #{inspect(Enum.map(effects, & &1.name))}"
  )

  :ok = Actor.command(knight, :strike, target: target)

  receive do
    {:delta, ref, _, [{:change, _, %{"xp" => xp}, _}]} when ref == rewards.id ->
      {:error, :not_found} = World.get(world, target)
      IO.puts("Second strike   Skeleton defeated, knight earns #{xp} XP")

    {:delta, ref, _, [{:change, _, %{"hp" => hp}, _}]} when ref == health.id ->
      IO.puts("Second strike   Skeleton survives with #{hp} HP")
  after
    5_000 -> raise "The second strike never landed"
  end

  {:ok, %{state: %{stamina: 3}}} = Actor.reload(knight)
after
  EntiaWorld.close(world)
  File.rm_rf!(dir)
end
