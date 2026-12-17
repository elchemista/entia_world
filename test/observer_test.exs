defmodule EntiaWorld.ObserverTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.{Actor, World}
  alias Woodland.Ranger

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    {:ok, w} = EntiaWorld.create(Woodland, path: Path.join(dir, "watch.redb"))
    on_exit(fn -> EntiaWorld.close(w) end)
    {:ok, viewer} = World.create_actor(w, Ranger, id: "ada", variant: :scout, x: -1)
    %{w: w, viewer: viewer}
  end

  defp next_change(view) do
    receive do
      message ->
        case World.handle_watch(view, message) do
          :ignore -> next_change(view)
          {:ok, next, []} -> next_change(next)
          result -> result
        end
    after
      2_000 -> flunk("No change for the spatial watch")
    end
  end

  test "a moving view keeps overlapping subscriptions, follows the player and hides inventory", %{
    w: w,
    viewer: v
  } do
    {:ok, [grove]} = World.populate(w, {0, 0})
    {:ok, [far]} = World.populate(w, {1, 0})
    {:ok, view} = World.watch(w, as: v, radius: 100, fields: [:x, :variant, :inventory])
    assert map_size(view.rows) == 2
    assert view.rows[{:ranger, "ada"}] == %{id: "ada", type: :ranger, variant: :scout, x: -1}
    assert Map.has_key?(view.rows, Actor.address(grove))
    assert is_nil(Actor.whereis(v))
    assert is_nil(Actor.whereis(grove))
    assert :ignore = World.handle_watch(view, :other)
    assert :ok = Actor.command(v, :walk, x: 1)
    assert {:ok, next, [{:changed, {:ranger, "ada"}, %{x: 1}}]} = next_change(view)
    assert next.subscriptions == view.subscriptions
    assert :ok = Actor.command(v, :walk, x: 16)
    assert {:ok, moved, changes} = next_change(next)
    assert {:left, Actor.address(grove)} in changes
    assert {:entered, %{id: far.id, type: :grove, x: 18}} in changes
    assert moved.subscriptions != next.subscriptions
    assert :ok = World.remove_actor(w, Actor.address(far))
    assert {:ok, final, [{:left, key}]} = next_change(moved)
    assert key == Actor.address(far)
    assert :ok = World.unwatch(final)
  end

  test "a target entering from a different cell wakes only the relevant watch", %{w: w, viewer: v} do
    {:ok, other} = World.create_actor(w, Ranger, id: 2, x: 40)
    {:ok, view} = World.watch(w, as: Actor.address(v), radius: 3, type: :ranger)
    assert :ok = Actor.command(other, :walk, x: -3)
    assert {:ok, next, [{:entered, %{id: 2, x: -3}}]} = next_change(view)
    assert :ok = Actor.command(other, :walk, x: -6)
    assert {:ok, last, [{:left, {:ranger, 2}}]} = next_change(next)
    assert :ok = World.unwatch(last)
  end

  test "a resync replaces invalid subscriptions and reconciles current state", %{w: w, viewer: v} do
    {:ok, view} = World.watch(w, as: v, radius: 5, max_pending: 1)
    :ok = Actor.command(v, :walk, x: 1)
    :ok = Actor.command(v, :walk, x: 2)
    assert_receive {:resync_required, id}, 2_000

    assert {:ok, next, [{:changed, _, %{x: 2}}]} =
             World.handle_watch(view, {:resync_required, id})

    assert :ignore = World.handle_watch(next, {:resync_required, id})
    assert :ok = Actor.command(v, :walk, x: 3)
    assert {:ok, last, [{:changed, _, %{x: 3}}]} = next_change(next)
    assert :ok = World.unwatch(last)
  end

  test "deleting the observer closes the watch", %{w: w, viewer: v} do
    assert {:error, :invalid_radius} = World.watch(w, as: v, radius: -1)
    assert {:error, :unknown_actor} = World.watch(w, as: {:unknown, 99}, radius: 1)
    {:ok, view} = World.watch(w, as: v, radius: 2)
    assert :ok = World.remove_actor(w, Actor.address(v))
    assert {:error, :not_found} = next_change(view)
  end
end
