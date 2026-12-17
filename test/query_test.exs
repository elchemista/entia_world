defmodule EntiaWorld.QueryTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.{Actor, World}
  alias Playground.{Beacon, Counter, Resident, Sandbox}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    {:ok, world} = EntiaWorld.create(Sandbox, path: Path.join(dir, "view.redb"))
    on_exit(fn -> EntiaWorld.close(world) end)
    {:ok, viewer} = World.create_actor(world, Counter, id: "agent", x: -1)
    {:ok, beacon} = World.create_actor(world, Beacon, id: 2, x: 2, y: 0)
    %{world: world, viewer: viewer, beacon: beacon}
  end

  test "exact radius crosses negative cell boundaries without starting passive emitters", %{
    world: w,
    viewer: v,
    beacon: b
  } do
    {:ok, _} = World.create_actor(w, Beacon, id: 3, x: 2, y: 1)
    assert {:ok, [^b]} = World.nearby(w, {-1, 0}, type: :beacon, radius: 3)
    assert {:ok, [%{source: {:beacon, 2}, name: :signal}]} = World.effects(v)
    assert {:error, :too_many_cells} = World.nearby(w, {0, 0}, radius: 1_000_000)
    assert {:error, :invalid_limit} = World.find(w, limit: 0)
    assert {:error, :unknown_actor} = World.find(w, type: :unknown)
    assert {:ok, [_]} = World.find(w, limit: 1)
    assert {:error, :passive} = Actor.activate(b)
    assert {:error, :passive} = Actor.send(b, :ignore)
    assert is_nil(Actor.whereis(v))
    assert is_nil(Actor.whereis(b))
    assert :ok = World.remove_actor(w, Actor.address(b))
    assert {:ok, []} = World.effects(v)
  end

  test "an observation filters hidden actors and projects public fields only", %{
    world: w,
    viewer: v
  } do
    {:ok, _} = World.create_actor(w, Counter, id: 3, x: 1, status: :hidden)
    {:ok, _} = World.create_actor(w, Counter, id: 4, x: 3)

    assert {:ok, [%{id: "agent", type: :counter, value: 0} = row]} =
             World.observe(w, as: v, radius: 3, fields: [:secret, :value], type: :counter)

    assert map_size(row) == 3
    assert {:ok, [_, _]} = World.observe(w, as: {:counter, "agent"}, radius: 3)
    assert :ok = Actor.command(v, :move, [x: 100], as: :owner)
    assert {:ok, []} = World.observe(w, as: v, radius: 3, type: :beacon)
  end

  test "one movement exits and enters the subscribed cells at one revision", %{
    world: w,
    viewer: v
  } do
    {:ok, old} = World.subscribe(w, at: {-1, 0}, type: :counter, fields: [:x])
    {:ok, next} = World.subscribe(w, at: {1, 0}, type: :counter, fields: [:x])
    assert_receive {:snapshot, sid, _, [{key, %{"x" => -1}}]} when sid == old.id
    :ok = Actor.command(v, :move, [x: 2], as: :owner)
    assert_receive {:delta, sid, rev, [{:exit, ^key}]} when sid == old.id
    assert_receive {:delta, sid, ^rev, [{:enter, ^key, %{"x" => 2}}]} when sid == next.id
    assert {:ok, %{revision: ^rev}} = Actor.reload(v)
    assert :ok = EntiaDB.unsubscribe(old)
    assert :ok = EntiaDB.unsubscribe(next)
  end

  test "children use keyed native membership and have independent leases", %{world: w} do
    {:ok, parent} = World.create_actor(w, Resident, id: 2)
    {:ok, child} = World.create_actor(w, Counter, id: "a", resident_id: 2)
    {:ok, _} = World.create_actor(w, Counter, id: "b", resident_id: "2")
    assert {:ok, [^child]} = World.children(parent, :counter)
    assert {:error, :unknown_relation} = World.children(child, :beacon)
    assert {:ok, 2} = Actor.command(child, :add, amount: 1)
    assert :ok = World.remove_actor(w, Actor.address(child))
    assert {:ok, []} = World.children(parent, :counter)
  end

  test "a revision covers writes between a projection and a subscription", %{world: w, viewer: v} do
    opts = [at: {-1, 0}, type: :counter, fields: [:value]]
    assert {:ok, [{key, %{"value" => 0}}], revision} = World.snapshot(w, opts)
    assert {:ok, 6} = Actor.command(v, :add, amount: 3)
    assert {:ok, sub} = World.subscribe(w, [since: revision] ++ opts)
    assert_receive {:delta, sid, newer, [{:change, ^key, %{"value" => 6}, []}]} when sid == sub.id
    assert newer > revision
    assert :ok = EntiaDB.unsubscribe(sub)
  end
end
