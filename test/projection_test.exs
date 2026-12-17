defmodule EntiaWorld.ProjectionTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.{Actor, World}
  alias Playground.{Counter, OpenScene, Sandbox}

  @moduletag :tmp_dir

  defp open(dir, module, opts \\ []) do
    {:ok, world} =
      EntiaWorld.create(module, [path: Path.join(dir, "view.redb"), projection: [:value]] ++ opts)

    on_exit(fn -> EntiaWorld.close(world) end)
    {:ok, a} = World.create_actor(world, Counter, id: 1, x: -1)
    {:ok, b} = World.create_actor(world, Counter, id: 2, status: :hidden)
    {world, a, b}
  end

  test "one compressed projection serves many readers, excludes private data and tracks deltas",
       %{tmp_dir: dir} do
    {w, a, b} = open(dir, OpenScene)
    {:ok, _} = World.create_actor(w, Counter, id: 3, x: 1_000_000)
    assert [] == World.cached_cells(w)
    opts = [as: a, fields: [:value], radius: 2]
    assert {:ok, expected} = World.observe(w, [fresh: true] ++ opts)
    assert length(expected) == 2
    assert [] == World.cached_cells(w)

    1..50
    |> Task.async_stream(fn _ -> World.observe(w, opts) end, timeout: :infinity)
    |> Enum.each(fn result -> assert {:ok, {:ok, ^expected}} = result end)

    assert {:ok, 2} = World.sync_projection(w)
    assert [{-1, 0}, {0, 0}] == Enum.sort(World.cached_cells(w))
    cell = EntiaDB.World.cell(w.selector, -1, 0)
    cache = EntiaWorld.Cells.get(w, cell)
    assert :ets.info(cache.table, :compressed)
    assert {:ok, row} = EntiaDB.Cache.get(cache, :counter, 1)
    assert row == %{"x" => -1, "y" => 0, "value" => 0}
    assert :error = EntiaDB.Cache.get(cache, :counter, 2)
    assert :error = EntiaDB.Cache.get(cache, :counter, 3)
    assert is_nil(Actor.whereis(a))
    assert is_nil(Actor.whereis(b))
    assert {:ok, 8} = Actor.command(b, :add, amount: 4)
    {:ok, _} = World.sync_projection(w)
    {:ok, results} = World.observe(w, opts)
    assert %{type: :counter, id: 2, value: 8} in results
    assert :ok = Actor.command(b, :move, [x: 100], as: :owner)
    {:ok, _} = World.sync_projection(w)
    assert {:ok, [%{id: 1}]} = World.observe(w, opts)

    assert :error =
             EntiaDB.Cache.get(
               EntiaWorld.Cells.get(w, EntiaDB.World.cell(w.selector, 0, 0)),
               :counter,
               2
             )

    refute {10, 0} in World.cached_cells(w)
    assert {:ok, [%{id: 2}]} = World.observe(w, as: b, radius: 1)
    assert {10, 0} in World.cached_cells(w)
    assert {:ok, %{state: %{secret: %{enabled: true}, value: 8}}} = Actor.reload(b)
  end

  test "a visibility rule still sees authoritative private fields", %{tmp_dir: dir} do
    {w, a, _} = open(dir, Sandbox)
    assert {:ok, _} = World.sync_projection(w)
    assert {:ok, [%{id: 1}]} = World.observe(w, as: a, radius: 2, fields: [:value])
    assert World.cached_cells(w) == []
  end

  test "a hard cap evicts old projections and they reload from the DB", %{tmp_dir: dir} do
    {w, a, b} = open(dir, OpenScene, cache_cells: 1)
    assert {:ok, [%{id: 1}]} = World.observe(w, as: a, radius: 0)
    assert [{-1, 0}] = World.cached_cells(w)
    old = EntiaWorld.Cells.get(w, EntiaDB.World.cell(w.selector, -1, 0))
    ref = Process.monitor(old.cache)
    assert {:ok, [%{id: 2}]} = World.observe(w, as: b, radius: 0)
    assert_receive {:DOWN, ^ref, :process, _, _}
    assert [{0, 0}] = World.cached_cells(w)
    assert {:ok, [%{id: 1}]} = World.observe(w, as: a, radius: 0)
    assert [{-1, 0}] = World.cached_cells(w)
  end

  test "an unused cell releases the native subscription, ETS and worker", %{tmp_dir: dir} do
    {w, a, _} = open(dir, OpenScene, cache_idle: 100)
    assert {:ok, [_]} = World.observe(w, as: a, radius: 0)
    view = EntiaWorld.Cells.get(w, EntiaDB.World.cell(w.selector, -1, 0))
    ref = Process.monitor(view.cache)
    assert_receive {:DOWN, ^ref, :process, _, _}, 2_000
    assert :undefined == :ets.info(view.table)
    assert World.cached_cells(w) == []
    assert {:ok, ^a} = Actor.reload(a)
  end
end
