defmodule EntiaWorld.ReliabilityTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.{Actor, World}
  alias Playground.{Reliable, ReliableWorld}

  @moduletag :tmp_dir
  @moduletag :capture_log

  setup %{tmp_dir: dir} do
    {:ok, w} = EntiaWorld.create(ReliableWorld, path: Path.join(dir, "reliable.redb"))
    on_exit(fn -> if Process.alive?(w.owner), do: EntiaWorld.close(w) end)
    {:ok, a} = World.create_actor(w, Reliable, id: "a")
    {:ok, b} = World.create_actor(w, Reliable, id: "b")
    %{w: w, a: a, b: b}
  end

  defp value(actor) do
    {:ok, current} = Actor.reload(actor)
    current.state.value
  end

  defp eventually(fun, tries \\ 250) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("condition not reached")
      true -> Process.sleep(20) && eventually(fun, tries - 1)
    end
  end

  test "a message that always raises stops neither its actor nor the world", ctx do
    %{w: w, a: a, b: b} = ctx
    other = Actor.whereis(b)
    {:ok, _} = Actor.send(a, :poison)
    {:ok, _} = Actor.send(a, :add, by: 3)
    eventually(fn -> value(a) == 3 end)
    assert Process.alive?(w.owner)
    assert Actor.whereis(b) == other
    assert Actor.call(a, :ping) == :pong
    assert {:ok, [{_, _, failure}], _} = EntiaDB.scan(w.db, :ew_failure)
    assert failure["reason"] =~ "poison"
  end

  test "heavy work leaves no large heap behind, also in an actor that never rests", ctx do
    %{w: w, a: a} = ctx

    assert {:ok, 300_000} =
             Actor.transaction(w, Actor.address(a), fn -> length(Enum.to_list(1..300_000)) end)

    assert Actor.call(a, :ping) == :pong
    assert {:memory, bytes} = Process.info(Actor.whereis(a), :memory)
    assert bytes < 2 * 1024 * 1024
  end

  test "two actors commanding each other do not wait for one another", ctx do
    %{w: w, a: a, b: b} = ctx

    cross = fn from, to ->
      Task.async(fn ->
        Actor.transaction(w, Actor.address(from), fn ->
          Process.sleep(50)
          Actor.command(to, :add, by: 1)
        end)
      end)
    end

    {us, results} = :timer.tc(fn -> Task.await_many([cross.(a, b), cross.(b, a)], 60_000) end)
    assert results == [{:ok, :ok}, {:ok, :ok}]
    assert us < 6_000_000
    assert {value(a), value(b)} == {1, 1}
  end

  test "concurrent atomic commands retry conflicts", %{w: w, a: a, b: b} do
    commands = for actor <- [a, b], do: {Actor.address(actor), :add, %{by: 1}}

    results =
      1..30
      |> Task.async_stream(fn _ -> Actor.atomic(w, commands) end,
        max_concurrency: 10,
        timeout: 60_000
      )
      |> Enum.map(&elem(&1, 1))

    assert Enum.all?(results, &(&1 == {:ok, [:ok, :ok]}))
    assert {value(a), value(b)} == {30, 30}
  end
end
