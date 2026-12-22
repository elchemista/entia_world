defmodule EntiaWorld.TrackedTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.Tracked

  # A screen of three parts. Each computation is reported to the test.
  defp screen(parts, lifetime \\ fn _ -> 60_000 end) do
    Tracked.run(parts, lifetime, fn ->
      {part(:ships, [:ship]), part(:gold, [:gold]),
       Tracked.keep(:power, fn ->
         send(self(), :power)
         part(:ships, [:ship]) + 1
       end)}
    end)
  end

  defp part(key, types) do
    Tracked.keep(key, fn ->
      send(self(), key)
      Enum.each(types, &Tracked.read/1)
      1
    end)
  end

  defp computed(acc \\ []) do
    receive do
      key -> computed([key | acc])
    after
      0 -> Enum.sort(acc)
    end
  end

  test "only the parts that read a changed type are computed again" do
    parts = Tracked.new()
    assert screen(parts) == {1, 1, 2}
    assert computed() == [:gold, :power, :ships]
    screen(parts)
    assert computed() == []

    Tracked.changed(parts, [:gold])
    screen(parts)
    assert computed() == [:gold]

    # Power read ships through another part, already kept.
    Tracked.changed(parts, [:ship, :unknown])
    screen(parts)
    assert computed() == [:power, :ships]

    Tracked.clear(parts)
    screen(parts)
    assert computed() == [:gold, :power, :ships]
    assert Tracked.close(parts) == :ok
  end

  test "a part lives as long as its shortest-lived type" do
    parts = Tracked.new()
    lifetime = fn type -> %{ship: 40, gold: 0}[type] end
    screen(parts, lifetime)
    computed()
    screen(parts, lifetime)
    assert computed() == [:gold]
    Process.sleep(50)
    screen(parts, lifetime)
    assert computed() == [:gold, :power, :ships]
  end

  test "a cached child passes its remaining lifetime to every parent" do
    parts = Tracked.new()
    Tracked.run(parts, fn _ -> 10_000 end, fn -> part(:ships, [:ship]) end)
    expiry = :ets.lookup_element(parts.table, :ships, 2)

    Tracked.run(parts, fn _ -> 60_000 end, fn ->
      Tracked.keep(:fleet, fn ->
        Tracked.keep(:power, fn -> part(:ships, [:ship]) end)
      end)
    end)

    assert computed() == [:ships]
    assert :ets.lookup_element(parts.table, :power, 2) == expiry
    assert :ets.lookup_element(parts.table, :fleet, 2) == expiry
  end

  test "a part that lags on purpose reports only the types it names" do
    parts = Tracked.new()

    lag = fn ->
      Tracked.run(parts, &%{gold: 0, ship: 60_000}[&1], fn ->
        Tracked.keep(:lag, fn -> Tracked.only([:ship], fn -> part(:inner, [:gold]) end) end)
      end)
    end

    assert lag.() == 1
    assert computed() == [:inner]
    lag.()
    assert computed() == []
  end

  test "a shared cache passes on what its values were read from" do
    parts = Tracked.new()

    shared = fn ->
      Tracked.run(parts, fn _ -> 60_000 end, fn ->
        {value, reads} = Tracked.capture(fn -> part(:purse, [:gold]) + 6 end)
        assert reads == [:gold]

        Tracked.keep(:page, fn ->
          assert Tracked.recording?()
          send(self(), :page)
          Tracked.replay(reads)
          value
        end)
      end)
    end

    assert shared.() == 7
    Tracked.changed(parts, [:gold])
    shared.()
    assert computed() == [:page, :page, :purse, :purse]
  end

  test "outside a run, or after one that raised, everything is computed" do
    parts = Tracked.new()
    assert_raise RuntimeError, fn -> Tracked.run(parts, fn _ -> 1 end, fn -> raise "no" end) end
    refute Tracked.recording?()
    assert Tracked.read(:gold) == :ok
    assert part(:ships, [:ship]) == 1
    assert part(:ships, [:ship]) == 1
    assert computed() == [:ships, :ships]
  end
end
