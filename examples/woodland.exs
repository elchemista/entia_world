alias EntiaWorld.{Actor, World}
dir = Examples.tmp_dir!()
{:ok, world} = EntiaWorld.create(Woodland, path: Path.join(dir, "forest.redb"))

try do
  {:ok, [grove]} = World.populate(world, {0, 0})
  {:ok, []} = World.populate(world, {0, 0})
  {:ok, scout} = World.create_actor(world, Woodland.Ranger, id: "Ada", variant: :scout)
  {:ok, recipe} = World.lookup(world, :recipe, "tonic")
  IO.puts("Tonic ingredients  #{inspect(recipe.ingredients())}")
  IO.puts("Scout art  #{inspect(World.presentation(world, :ranger, :scout))}")
  {:ok, actions} = World.interactions(scout, grove)
  IO.puts("At the grove  #{inspect(actions)}")
  :ok = Actor.equip(scout, :boots)
  :ok = Actor.use_item(scout, :tonic)
  {:ok, 12.0} = Actor.stat(scout, :speed)
  :ok = Actor.start_mission(scout, :gather, target: Actor.address(grove))
  {:ok, sub} = Actor.subscribe(scout, fields: [:inventory])
  {:ok, current} = Actor.reload(scout)

  if current.mission do
    receive do
      {:delta, id, _, _} when id == sub.id -> :ok
    after
      3000 -> raise "Gathering stalled"
    end
  end

  {:ok, %{state: %{inventory: %{tonic: 2}}}} = Actor.reload(scout)
  :ok = Actor.command(scout, :walk, x: 16)
  {:ok, 24.0} = Actor.stat(scout, :speed)
  {:ok, moved} = Actor.reload(scout)
  {:ok, scene} = World.scene(world, moved.revision)
  IO.puts("Speed doubled outside the grove. Saved scene  #{inspect(scene)}")
after
  EntiaWorld.close(world)
  File.rm_rf!(dir)
end
