defmodule EntiaWorld.WoodlandTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias EntiaWorld.{Actor, World}
  alias Playground.Woods
  alias Woodland.{Grove, Ranger}
  @moduletag :tmp_dir

  defp open(opts, module) do
    {:ok, world} = EntiaWorld.create(module, opts)
    on_exit(fn -> if Process.info(world.owner), do: EntiaWorld.close(world) end)
    world
  end

  setup %{tmp_dir: dir} do
    opts = [path: Path.join(dir, "forest.redb"), seed: 33]
    %{w: open(opts, Woodland), opts: opts}
  end

  test "art is shared, versioned and filtered by ruleset, without private defaults", %{
    w: w,
    opts: opts
  } do
    assets = World.assets(w)

    assert %{sprite: "scout.webp", animation: %{moving: "run", idle: "idle"}, anchor: [0.5, 1]} =
             World.presentation(w, :ranger, :scout)

    assert %{sprite: "ranger.webp"} = World.presentation(w, :ranger)
    assert %{sprite: "boots.webp"} = assets.items.boots
    refute Map.has_key?(assets.actors.ranger.variants.scout, :defaults)
    assert byte_size(assets.version) == 64
    full = open(opts, Woods)
    town = open(opts ++ [id: "town", ruleset: :town], Woods)
    assert World.assets(town).version != World.assets(full).version
    assert is_nil(World.presentation(town, :grove))
    assert {:error, :actor_not_allowed} = World.populate(town, {0, 0})
    assert {:ok, []} = World.find(town)
  end

  test "variants persist across reopening while explicit values win over defaults", %{
    w: w,
    opts: opts
  } do
    assert {:error, :unknown_variant} = World.create_actor(w, Ranger, id: 1, variant: :typo)

    assert {:error, {:invalid_field, :speed}} =
             World.create_actor(w, Ranger, id: 1, variant: :scout, speed: 500)

    {:ok, actor} = World.create_actor(w, Ranger, id: 1, variant: :scout, speed: 15)
    assert %{speed: 15, inventory: %{boots: 1}} = actor.state
    version = World.assets(w).version
    :ok = EntiaWorld.close(w)
    reopened = open(opts, Woodland)
    assert version == World.assets(reopened).version
    assert {:ok, %{state: %{speed: 15, variant: :scout}}} = World.get(reopened, {:ranger, 1})

    assert {:ok, [%{variant: :scout} = row]} =
             World.observe(reopened, as: {:ranger, 1}, radius: 2, fields: [:variant, :inventory])

    refute Map.has_key?(row, :inventory)
  end

  test "a discovered catalog stays local to the selected pack and honors explicit ordering", %{
    w: w,
    opts: opts
  } do
    other = open(opts, Woods)
    assert [%{key: "tonic"}] = World.catalog(w, :recipe)
    assert [%{key: "bread"}, %{key: "tonic"}] = World.catalog(other, :recipe)
    assert {:ok, Woodland.Recipe} = World.lookup(w, :recipe, "tonic")
    assert :error = World.lookup(w, :recipe, "bread")
    assert :error = World.lookup(w, :recipe, "unknown")
    assert [] == World.catalog(w, :absent)
    assert [] == World.catalog(open(opts, Crypt), :recipe)
  end

  test "racing generation and replay never respawn a removed grove", %{w: w, opts: opts} do
    entries =
      1..8
      |> Task.async_stream(fn _ -> World.populate(w, {-1, 0}) end, timeout: :infinity)
      |> Enum.flat_map(fn {:ok, {:ok, entries}} -> entries end)

    assert [grove] = entries
    assert grove.state.x == -14
    assert is_nil(Actor.whereis(grove))
    assert :ok = World.remove_actor(w, Actor.address(grove))
    :ok = EntiaWorld.close(w)
    reopened = open(opts, Woodland)
    assert {:ok, []} = World.populate(reopened, {-1, 0})
    assert {:ok, []} = World.find(reopened)
    assert {:ok, [_]} = World.populate(reopened, {0, 0})
  end

  test "menu, simulation and execution agree on target traits, sensors and range", %{
    w: w,
    opts: opts
  } do
    {:ok, player} = World.create_actor(w, Ranger, id: 1, x: -2)
    {:ok, [grove]} = World.populate(w, {0, 0})
    target = Actor.address(grove)

    assert {:ok,
            [
              %{action: :gather, available: false, reason: :out_of_range},
              %{action: :inspect, available: true}
            ]} = World.interactions(player, grove)

    assert {:ok, radius} = Actor.command(player, :inspect, target: target)
    assert radius == grove.state.radius
    assert {:error, :out_of_range} = Actor.simulate_mission(player, :gather, target: target)
    assert {:error, :out_of_range} = Actor.start_mission(player, :gather, target: target)
    assert {:error, :invalid_target} = Actor.command(player, :inspect)

    assert {:error, :invalid_target} =
             Actor.command(player, :inspect, target: Actor.address(player))

    foreign = open(opts ++ [id: "other"], Woodland)
    {:ok, stranger} = World.create_actor(foreign, Grove, id: 1, x: 0, y: 0, radius: 1)
    assert {:error, :invalid_target} = World.interactions(player, stranger)
    assert :ok = Actor.command(player, :walk, x: 12)
    assert {:error, :not_found} = World.interactions(player, grove)
    assert {:error, :not_found} = Actor.command(player, :inspect, target: target)
    assert {:ok, []} = World.observe(w, as: player, radius: 200, type: :grove)
    assert :ok = Actor.command(player, :walk, x: 1)

    assert {:ok, %{mission: %{phase: :mix}}} =
             Actor.simulate_mission(player, :gather, target: target)

    assert {:ok, %{mission: nil}} = Actor.reload(player)
    assert :ok = World.remove_actor(w, target)
    assert {:error, :not_found} = Actor.start_mission(player, :gather, target: target)
  end

  test "equipment, potions and passive zones change derived speed without compounding", %{w: w} do
    {:ok, a} = World.create_actor(w, Ranger, id: 1, variant: :scout)
    assert {:error, :wrong_item_kind} = Actor.use_item(a, :boots)
    assert {:error, :wrong_item_kind} = Actor.equip(a, :tonic)
    assert {:error, :unknown_item} = Actor.use_item(a, :fake)
    assert {:ok, ^a} = Actor.reload(a)
    assert :ok = Actor.equip(a, :boots)
    assert {:error, :out_of_stock} = Actor.equip(a, :boots)
    assert {:ok, 16} = Actor.stat(a, :speed)
    assert :ok = Actor.use_item(a, :tonic)
    assert :ok = Actor.use_item(a, :tonic)
    assert {:ok, 24.0} = Actor.stat(a, :speed)
    {:ok, [grove]} = World.populate(w, {0, 0})
    assert {:ok, 12.0} = Actor.stat(a, :speed)
    assert is_nil(Actor.whereis(grove))
    assert :ok = Actor.unequip(a, :feet)
    assert {:ok, 9.0} = Actor.stat(a, :speed)
    assert {:ok, %{state: %{inventory: %{boots: 1}, speed: 12}}} = Actor.reload(a)
  end

  test "an instant item is atomic and a timed bonus expires across reopening", %{opts: opts} do
    w = open(opts, Woods)
    {:ok, a} = World.create_actor(w, Ranger, id: 1, inventory: %{sprint: 1, snack: 1})
    assert :ok = Actor.use_item(a, :snack)
    assert {:ok, 11} = Actor.stat(a, :speed)
    assert :ok = Actor.use_item(a, :sprint)
    assert {:ok, 22} = Actor.stat(a, :speed)
    :ok = EntiaWorld.close(w)
    restarted = open(opts, Woods)
    {:ok, player} = World.get(restarted, {:ranger, 1})
    {:ok, sub} = Actor.subscribe(player, fields: [:active_items])
    {:ok, current} = Actor.reload(player)

    if current.state.active_items != %{} do
      assert_receive {:delta, id, _, _} when id == sub.id, 3_000
    end

    assert {:ok, 11} = Actor.stat(player, :speed)
    assert {:ok, %{state: %{active_items: active, inventory: bag}}} = Actor.reload(player)
    assert active == %{} and bag == %{}
  end

  test "scene history and callbacks are confined to committed transitions", %{opts: opts} do
    w = open(opts, Woods)
    {:ok, _} = Registry.register(EntiaWorld.Registry, {:walk_log, w.db}, nil)
    {:ok, actor} = World.create_actor(w, Ranger, id: 1, variant: :scout)
    assert {:ok, _} = Actor.simulate(actor, :walk, x: 12)
    refute_received {:walked, _, _, _}
    assert :ok = Actor.command(actor, :walk, x: 12)
    assert_receive {:walked, 12, rev, 12}

    assert capture_log(fn -> assert :ok = Actor.command(actor, :walk, x: 99) end) =~
             "notification failed"

    assert_receive {:walked, 99, _, 99}
    :ok = EntiaWorld.close(w)
    reopened = open(opts, Woods)

    assert {:ok, %{actor: %{x: 12} = row, art: %{sprite: "scout.webp"}}} =
             World.scene(reopened, rev)

    refute Map.has_key?(row, :inventory)
    assert {:ok, %{state: %{x: 99}}} = World.get(reopened, {:ranger, 1})
  end

  test "bounded recovery goes through the authorized command path", %{w: w} do
    {:ok, a} = World.create_actor(w, Ranger, id: 1, sight: 0)
    assert {:error, :denied} = Actor.command(a, :restore_sight)
    assert [{{:ranger, 1}, :ok}] = World.recover(w, 1)
    assert [] == World.recover(w, 1)
    assert {:ok, %{state: %{sight: 6}}} = Actor.reload(a)
  end
end
