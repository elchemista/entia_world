defmodule EntiaWorld.SpatialTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.Spatial

  test "entries appear in every cell they reach, until they move or leave" do
    index = Spatial.new(10)
    assert [{:cells, cells}] = Spatial.put(index, "a", {5, 5}, 6)
    assert "0:0" in cells and "1:0" in cells and "-1:0" in cells
    assert Spatial.put(index, "a", {5, 5}, 6) == []
    assert Spatial.candidates(index, "1:0") == ["a"]

    assert [_, _] = areas = Spatial.put(index, "a", {55, 5}, 0)
    assert Enum.sort(Spatial.touching(index, areas, ["0:0", "5:0", "9:9"])) == ["0:0", "5:0"]
    assert Spatial.candidates(index, "0:0") == []
    assert Spatial.candidates(index, "5:0") == ["a"]
    assert [{:cells, ["5:0"]}] = Spatial.delete(index, "a")
    assert Spatial.delete(index, "a") == []
    assert :ets.info(index.table, :size) == 0
  end

  test "a wide envelope is compared, not listed" do
    index = Spatial.new(10)
    assert [{:box, {-1000, -1000, 1000, 1000}}] = Spatial.put(index, :sun, {0, 0}, 1000)
    assert :ets.info(index.table, :size) == 2
    assert Spatial.candidates(index, "-100:99") == [:sun]
    assert Spatial.candidates(index, "101:0") == []
    area = Spatial.area(index, :sun)
    assert Spatial.touching(index, [area], ["0:0", "200:0"]) == ["0:0"]
    Spatial.put(index, :sun, {0, 0}, 1)
    assert Spatial.candidates(index, "90:0") == []
  end
end
