defmodule EntiaWorld.FamiliesTest do
  use ExUnit.Case, async: true
  alias EntiaDB, as: DB
  alias EntiaWorld.{CellView, Families}
  alias Playground.{Sky, SkyCell}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    {:ok, db} = DB.open(Path.join(dir, "sky.redb"))
    {:ok, _, _} = DB.execute(db, "DEFINE GROUP sky BY sky FOR body, chart")
    me = self()
    :persistent_term.put({SkyCell, me}, db)
    start_supervised!({DynamicSupervisor, name: SkyCell.supervisor(me)})

    put(db, [
      {1, x: 0, y: 0, kind: "star"},
      {2, parent: 1, kind: "planet"},
      {3, parent: 2, kind: "moon"},
      {10, x: 100, y: 0, kind: "star"},
      {11, parent: 10, kind: "planet"}
    ])

    {:ok, _} =
      Families.start_link(
        name: Sky.name(me),
        module: Sky,
        arg: {me, nil},
        db: db,
        selector: {:group, :sky, "a"},
        type: :body,
        cell_size: 10,
        cells: {SkyCell, me}
      )

    %{db: db, name: Sky.name(me), view: Sky.lookup(me), me: me}
  end

  defp put(db, bodies) do
    ops = for {id, fields} <- bodies, do: {:put, DB.object(:body, id), row(fields)}
    {:ok, rev} = DB.write(db, ops)
    rev
  end

  defp row(fields), do: Map.new([sky: "a"] ++ fields, fn {k, v} -> {to_string(k), v} end)

  defp built(c) do
    :ok = Families.prepare(c.name)
    computed()
  end

  defp change(c, bodies) do
    put(c.db, bodies)
    :ok = Families.sync(c.name)
    computed()
  end

  defp computed(ids \\ []) do
    receive do
      {:computed, id} -> computed([id | ids])
    after
      0 -> Enum.sort(ids)
    end
  end

  test "the first reader builds it, later commits touch one family", c do
    refute Families.ready?(c.name)
    assert change(c, [{12, parent: 10, kind: "planet"}]) == []
    assert built(c) == [1, 10]
    assert Families.members(c.view, 3) == [1, 2, 3]
    assert Families.members(c.view, 10) == [10, 11, 12]
    assert Families.get(c.view, :stars) == 2

    assert change(c, [{13, parent: 11, kind: "moon"}]) == [10]
    assert Families.members(c.view, 13) == [10, 11, 12, 13]
    assert Families.get(c.view, {:size, 10}) == 4
    assert Families.tagged(c.view, "moon") == [3, 13]
  end

  test "data the geometry ignores recomputes nothing but reaches the observers", c do
    built(c)
    assert change(c, [{2, parent: 1, kind: "planet", name: "Mars"}]) == []
    assert_received {:sky, %{bodies: [2], frame: nil}}
  end

  test "a subtree changes family, loses its root and returns", c do
    built(c)
    assert change(c, [{2, parent: 10, kind: "planet"}]) == [1, 10]
    assert Families.members(c.view, 3) == [10, 2, 3, 11]
    assert Families.members(c.view, 1) == [1]

    {:ok, _} = DB.write(c.db, [{:delete, DB.object(:body, 2)}])
    :ok = Families.sync(c.name)
    assert computed() == [3, 10]
    assert Families.root(c.view, 2) == nil
    assert Families.members(c.view, 3) == [3]

    # The child was committed first: its link brings it back.
    assert change(c, [{2, parent: 1, kind: "planet"}]) == [1]
    assert Families.members(c.view, 3) == [1, 2, 3]
    assert Families.get(c.view, {:size, 3}) == nil
    assert change(c, [{2, kind: "gone"}, {3, kind: "gone"}]) == [1]
    assert Families.tagged(c.view, "moon") == []
  end

  test "changing group cuts the branch even when its relatives are reloaded", c do
    built(c)
    assert change(c, [{2, parent: 1, kind: "planet", sky: "b"}]) == [1, 3]
    assert Families.root(c.view, 2) == nil
    assert Families.bodies(c.view, [2]) == %{}
    assert Families.members(c.view, 1) == [1]
    assert Families.members(c.view, 3) == [3]
    change(c, [{2, parent: 1, kind: "planet"}])
    assert Families.members(c.view, 3) == [1, 2, 3]
  end

  test "removing a sleeping star rebuilds the frame", c do
    built(c)
    refute Families.awake?(c.view, 1)
    {:ok, _} = DB.write(c.db, [{:delete, DB.object(:body, 1)}])
    :ok = Families.sync(c.name)
    assert Families.root(c.view, 1) == nil
    assert Families.get(c.view, :stars) == 1
  end

  test "a frame change places every family again", c do
    built(c)
    {:ok, _} = DB.write(c.db, [{:put, DB.object(:chart, 1), %{"sky" => "a", "scale" => 3}}])
    :ok = Families.sync(c.name)
    assert computed() == [1, 10]
    assert Families.candidates(c.view, "30:0") == [10]
    assert Families.candidates(c.view, "10:0") == []
    assert_received {:sky, %{frame: {%{scale: 1}, %{scale: 3}}, objects: [{:object, "chart", 1}]}}
    # A new star alters the frame through frame?/3.
    assert change(c, [{20, x: 5, y: 5, kind: "star"}]) == [1, 10, 20]
    assert Families.get(c.view, :stars) == 3
  end

  test "random edits match a projection built from nothing", c do
    built(c)
    :rand.seed(:exsss, {1, 2, 3})

    for _ <- 1..60 do
      put(c.db, for(_ <- 1..3, do: random()))

      if :rand.uniform(4) == 1,
        do: {:ok, _} = DB.write(c.db, [{:delete, DB.object(:body, :rand.uniform(30))}])

      if :rand.uniform(3) == 1, do: :ok = Families.sync(c.name)
      if :rand.uniform(3) == 1, do: Families.bodies(c.view, [:rand.uniform(30)])
    end

    :ok = Families.sync(c.name)
    {:ok, rows, _} = EntiaDB.fetch(c.db, :body, Enum.to_list(1..30))
    stored = for {id, _, row} <- rows, into: %{}, do: {id, Sky.body(id, row)}
    awake = for {{:body, id}, body} <- :ets.tab2list(c.view.table), into: %{}, do: {id, body}
    assert awake != %{} and awake == Map.take(stored, Map.keys(awake))
    assert Families.bodies(c.view, Enum.to_list(1..30)) == stored
    before = dump(c.view)
    GenServer.stop(Families.via(c.name))
    opts = [name: c.name, module: Sky, arg: {c.me, nil}, db: c.db, selector: {:group, :sky, "a"}]
    {:ok, _} = Families.start_link(opts ++ [type: :body, cell_size: 10])
    built(c)
    assert dump(Sky.lookup(c.me)) == before
  end

  # Parents have a smaller identity, so random trees have no cycles.
  defp random do
    id = :rand.uniform(30)
    kind = if id < 5, do: "star", else: "planet"
    parent = if id >= 5 and :rand.uniform(5) > 1, do: :rand.uniform(id - 1)
    {id, x: :rand.uniform(200), y: :rand.uniform(200), kind: kind, parent: parent}
  end

  defp waking?({name, _}), do: name in [:body, :awake, :awake_keys, :seen]
  defp waking?(key), do: key in [:generation, :revision]

  defp dump(view) do
    rows = :ets.tab2list(view.table) |> Enum.reject(&waking?(elem(&1, 0)))
    {Enum.sort(rows), Enum.sort(:ets.tab2list(view.cells.table))}
  end

  test "bodies are read when somebody asks and forgotten when nobody does", c do
    built(c)
    refute Families.awake?(c.view, 1)
    assert Families.get(c.view, {:body, 2}) == nil
    assert %{2 => %{kind: "planet"}} = found = Families.bodies(c.view, [2, 99])
    assert map_size(found) == 1
    assert computed() == [1]
    assert Families.awake?(c.view, 1) and not Families.awake?(c.view, 10)
    assert Families.get(c.view, {:seen, 3}) == "moon"
    # Awake, it is read without a call and follows its changes.
    :sys.suspend(c.view.owner)
    assert %{3 => _} = Families.bodies(c.view, [3])
    :sys.resume(c.view.owner)
    assert change(c, [{2, parent: 1, kind: "dwarf"}]) == [1]
    assert %{2 => %{kind: "dwarf"}} = Families.bodies(c.view, [2])

    :ets.insert(c.view.used, {1, System.monotonic_time(:millisecond) - 120_000})
    send(c.view.owner, :rest)
    :ok = Families.sync(c.name)
    refute Families.awake?(c.view, 1)
    assert Families.get(c.view, {:body, 2}) == nil and Families.get(c.view, {:seen, 3}) == nil
    # Asleep, it still knows its members, and which changes matter.
    assert Families.members(c.view, 3) == [1, 2, 3]
    assert change(c, [{2, parent: 1, kind: "dwarf", name: "Ceres"}]) == []
    assert change(c, [{2, parent: 1, kind: "planet"}]) == [1]
    refute Families.awake?(c.view, 1)
  end

  test "a family that acts at a distance never sleeps", c do
    built(c)
    assert change(c, [{11, parent: 10, kind: "hole"}]) == [10]
    assert Families.awake?(c.view, 10)
    :ets.insert(c.view.used, {10, System.monotonic_time(:millisecond) - 120_000})
    send(c.view.owner, :rest)
    :ok = Families.sync(c.name)
    assert Families.awake?(c.view, 10)
    # Once harmless it may rest like the others.
    assert change(c, [{11, parent: 10, kind: "planet"}]) == [10]
    :ets.insert(c.view.used, {10, System.monotonic_time(:millisecond) - 120_000})
    send(c.view.owner, :rest)
    :ok = Families.sync(c.name)
    refute Families.awake?(c.view, 10)
  end

  test "shared values last until the next change", c do
    built(c)
    value = fn -> Families.memo(c.view, :total, &make_ref/0) end
    first = value.()
    assert value.() == first
    change(c, [{2, parent: 1, kind: "planet", x: 1}])
    refute value.() == first
  end

  test "open cells publish one change per burst and serve any recent cursor", c do
    {:ok, first} = CellView.snapshot(SkyCell, c.me, "0:0")
    assert first.rows |> Map.keys() |> Enum.sort() == [1, 2, 3]
    assert {:ok, %{ids: [1, 2, 3]}} = CellView.compact(SkyCell, c.me, "0:0")
    assert {:ok, _} = CellView.snapshot(SkyCell, c.me, "7:7")

    for n <- 1..5, do: put(c.db, [{2, parent: 1, kind: "planet", name: "#{n}"}])
    assert_receive {:cell_delta, %{put: %{2 => %{"name" => "5"}}}}, 1_000

    put(c.db, [{4, parent: 1, kind: "planet"}])
    assert_receive {:cell_delta, %{put: %{4 => _}} = last}, 1_000
    {:ok, merged} = CellView.changes(SkyCell, c.me, "0:0", first.epoch, first.version)
    assert merged.version == last.version
    assert merged.put |> Map.keys() |> Enum.sort() == [2, 4]
    assert {:ok, nil} = CellView.changes(SkyCell, c.me, "0:0", first.epoch, last.version)
    assert {:snapshot, _} = CellView.changes(SkyCell, c.me, "0:0", "other", last.version)
    assert {:snapshot, _} = CellView.changes(SkyCell, c.me, "0:0", first.epoch, 0)
  end

  test "a cell that cannot be computed asks for repair and recovers", c do
    {:ok, _} = CellView.snapshot(SkyCell, c.me, "0:0")
    put(c.db, [{2, parent: 1, kind: "planet", name: "broken"}])
    assert_receive {:cell_repair, "0:0"}, 1_000
    assert {:error, :broken} = CellView.snapshot(SkyCell, c.me, "0:0")
    put(c.db, [{2, parent: 1, kind: "planet", name: "fixed"}])
    :ok = Families.sync(c.name)
    assert {:ok, %{rows: %{2 => %{"name" => "fixed"}}}} = CellView.snapshot(SkyCell, c.me, "0:0")
  end
end
