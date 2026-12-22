defmodule EntiaWorld.DirectoryTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.{Directory, Pyramid}

  test "a row is found under each of its keys until it moves or leaves" do
    d = Directory.new()
    assert Directory.put(d, 1, :ship, [{:at, "Genoa"}, {:owner, "ada"}, {:owner, "ada"}]) == nil
    assert Directory.put(d, 2, :raft, [{:at, "Genoa"}]) == nil
    assert Directory.at(d, {:at, "Genoa"}) == [:ship, :raft]
    assert Directory.at_any(d, [{:at, "Genoa"}, {:owner, "ada"}]) == [:ship, :raft]
    assert Directory.keys(d, 1) == [{:at, "Genoa"}, {:owner, "ada"}]

    assert Directory.put(d, 1, :galleon, [{:at, "Tunis"}, {:owner, "ada"}]) == :ship
    assert Directory.at(d, {:at, "Genoa"}) == [:raft]
    assert Directory.at(d, {:owner, "ada"}) == [:galleon]
    assert Directory.get(d, 1) == :galleon

    assert Directory.delete(d, 1) == :galleon
    assert Directory.delete(d, 1) == nil
    assert Directory.at(d, {:owner, "ada"}) == []
    assert Directory.get(d, 1) == nil
    assert Directory.delete(d, 2) == :raft
    assert :ets.info(d.table, :size) == 0
  end

  test "a reader never misses a row that keeps moving" do
    d = Directory.new()
    Directory.put(d, 1, 0, [:a, :fleet])
    reader = Task.async(fn -> for _ <- 1..5_000, do: length(Directory.at(d, :fleet)) end)
    for n <- 1..5_000, do: Directory.put(d, 1, n, [if(rem(n, 2) == 0, do: :a, else: :b), :fleet])
    assert reader |> Task.await() |> Enum.uniq() == [1]
  end

  # Everything that really touches the area must be among the candidates.
  test "random routes and areas always meet in a cell" do
    :rand.seed(:exsss, {1, 2, 3})
    point = fn span -> {(:rand.uniform() - 0.5) * span, (:rand.uniform() - 0.5) * span} end

    for _ <- 1..3_000 do
      span = 10 ** :rand.uniform(5)
      {x, y} = from = point.(span)
      {u, v} = to = point.(span)
      t = :rand.uniform()
      {cx, cy} = {x + (u - x) * t, y + (v - y) * t}
      r = :rand.uniform() * 40
      box = {cx - r, cy - r, cx + r, cy + r}

      route = Pyramid.path([{from, to}], 32)
      assert route != [] and length(route) <= 16
      {:ok, cells} = Pyramid.over(box, 32)
      assert Enum.any?(cells, &(&1 in route))

      zone = Pyramid.area(box, 32)

      case Pyramid.along([{from, to}], 32) do
        {:ok, crossed} -> assert Enum.any?(zone, &(&1 in crossed))
        :many -> assert max(abs(u - x), abs(v - y)) > 32 * 80
      end
    end
  end

  test "short shapes use small cells, long ones large cells, endless ones none" do
    assert Pyramid.path([{{1, 1}, {2, 2}}], 32) == [{0, 0, 0}]
    assert [{3, _, _} | _] = Pyramid.path([{{0, 0}, {20_000, 0}}], 32)
    assert Pyramid.path([{{0, 0}, {1.0e12, 0}}], 32) == []
    assert Pyramid.path([], 32) == []
    assert Pyramid.over({0, 0, 1.0e5, 1.0e5}, 32) == :many
    assert Pyramid.along([{{0, 0}, {1.0e6, 0}}], 32) == :many
    # The limits are a choice of the game.
    fine = Pyramid.path([{{0, 0}, {3_000, 0}}], 32, cells: 200)
    assert length(fine) > 16 and Enum.all?(fine, &(elem(&1, 0) == 0))
    assert {:ok, _} = Pyramid.along([{{0, 0}, {1.0e6, 0}}], 32, cells: 50_000)
    assert Pyramid.over({0, 0, 100, 100}, 32, cells: 4) == :many
    assert length(Pyramid.area({0, 0, 100, 100}, 32, cells: 2)) <= 2
    # A diagonal does not list the square around it.
    assert length(Pyramid.path([{{0, 0}, {150, 150}}], 32)) < 25
  end
end
