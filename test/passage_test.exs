defmodule EntiaWorld.PassageTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.Passage

  # A drunk crosses the square: ten metres east in ten seconds, then ten north.
  @noon ~U[2026-01-01 12:00:00.000000Z]
  defp at(seconds), do: DateTime.add(@noon, round(seconds * 1_000_000), :microsecond)

  defp walk(time) do
    case DateTime.diff(time, @noon, :microsecond) / 1_000_000 do
      s when s <= 10 -> {s, 0.0}
      s -> {10.0, s - 10}
    end
  end

  defp route(from \\ 0, until \\ 20), do: Passage.legs(at(from), at(until), [at(10)], &walk/1)

  test "the guard knows beforehand when the drunk comes near and leaves" do
    assert Passage.windows(route(), {5, 0}, 2) == [{at(3), at(7)}]
    assert Passage.windows(route(), {5, 9}, 2) == []
    assert Passage.crosses?(route(), {5, 0}, 2)
    refute Passage.crosses?(route(), {5, 9}, 2)
  end

  test "a turn inside the circle does not split the visit" do
    assert Passage.windows(route(), {10, 0}, 3) == [{at(7), at(13)}]
  end

  test "a window starts and ends with the time asked for" do
    assert Passage.windows(route(4, 6), {5, 0}, 2) == [{at(4), at(6)}]
    assert route(6, 6) == []
    assert route(8, 4) == []
  end

  test "sight changes along the way, and a hidden stretch opens two windows" do
    legs =
      Enum.flat_map(
        route(),
        &Passage.legs(&1.from, &1.until, [at(4), at(6)], fn t -> walk(t) end)
      )

    hidden = fn leg -> unless leg.from == at(4), do: 2 end
    assert Passage.windows(legs, {5, 0}, hidden) == [{at(3), at(4)}, {at(6), at(7)}]
  end

  test "whoever stands still is inside all the time or never" do
    legs = Passage.legs(at(0), at(5), [], fn _ -> {1, 1} end)
    assert Passage.windows(legs, {0, 0}, 2) == [{at(0), at(5)}]
    assert Passage.windows(legs, {0, 0}, 1) == []
  end
end
