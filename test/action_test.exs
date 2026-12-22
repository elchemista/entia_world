defmodule EntiaWorld.ActionTest do
  use ExUnit.Case, async: true
  alias EntiaDB.Ecto, as: Records
  alias EntiaWorld.{Action, Actor, World}
  alias Playground.{CitizenRecord, HarbourWorld, Hold, Pilot, Port, Ship, Trader}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    {:ok, w} = EntiaWorld.create(HarbourWorld, path: Path.join(dir, "harbour.redb"))
    on_exit(fn -> if Process.alive?(w.owner), do: EntiaWorld.close(w) end)
    {:ok, ship} = World.create_actor(w, Ship, id: "argo")
    {:ok, _} = World.create_actor(w, Port, id: 7)

    start_supervised!(
      {EntiaWorld.Inboxes, fn -> for t <- [:ship, :port, :trader, :pilot], do: {w, t} end}
    )

    %{w: w, ship: ship}
  end

  defp state(w, address) do
    {:ok, actor} = World.get(w, address)
    actor.state
  end

  defp eventually(check, left \\ 200) do
    cond do
      check.() -> :ok
      left == 0 -> flunk("condition not reached")
      true -> Process.sleep(10) && eventually(check, left - 1)
    end
  end

  test "an action is a function that obeys the rules of its actor", %{w: w, ship: ship} do
    assert :ok = Ship.burn(ship, fuel: 4)
    assert state(w, {:ship, "argo"}).fuel == 6
    assert {:error, :no_fuel} = Ship.burn(ship, %{fuel: 7})
    assert {:error, {:invalid_param, :port}} = Ship.dock(ship, port: %{})
    assert {:error, :forbidden} = Ship.dock(ship, [port: 7], as: :pirate)
    # An ability brings its own functions, and the limits of its fields.
    assert :ok = Hold.load(ship, crates: 5)
    assert {:error, {:invalid_field, :crates}} = Hold.load({w, {:ship, "argo"}}, crates: 1)
    assert Map.has_key?(Actor.actions(ship), :burn)
    assert {:error, :not_found} = Ship.burn({w, {:ship, "ghost"}}, fuel: 1)
  end

  test "actions compose into one transition that fails as a whole", %{w: w, ship: ship} do
    assert {:error, :no_fuel} = Ship.sail(ship, port: 7, fuel: 99)
    assert %{fuel: 10} = before = state(w, {:ship, "argo"})
    assert before.port == nil
    assert :ok = Ship.sail(ship, port: 7, fuel: 3)
    assert %{fuel: 7, port: 7} = state(w, {:ship, "argo"})
  end

  test "an event starts actions elsewhere, now or later, and those start others", ctx do
    %{w: w, ship: ship} = ctx
    assert :ok = Ship.dock(ship, port: 7)
    # The berth joined the commit of the ship.
    assert %{guests: ["argo"], crew: 5} = state(w, {:port, 7})
    # The welcome came by message, and its own event reached the ship again.
    eventually(fn -> state(w, {:ship, "argo"}).log == ["hello"] end)

    # One of the two ports does not exist: the other still hears.
    assert :ok = Ship.leave(ship)

    eventually(fn ->
      state(w, {:port, 7}) |> Map.take([:guests, :gone]) == %{guests: [], gone: 1}
    end)
  end

  test "a refusal in the same commit undoes the event", %{w: w, ship: ship} do
    {:ok, port} = World.get(w, {:port, 7})
    :ok = Port.close(port)
    assert {:error, :port_closed} = Ship.dock(ship, port: 7)
    assert state(w, {:ship, "argo"}).port == nil
    # Nobody stands at a port that does not exist, so nobody refuses.
    assert :ok = Ship.dock(ship, port: 8)
  end

  @tag :capture_log
  test "a synchronous refusal rolls back the delivery and lets the next message through", ctx do
    %{w: w, ship: ship} = ctx
    {:ok, port} = World.get(w, {:port, 7})
    :ok = Port.close(port)
    {:ok, pid} = Actor.activate(ship)
    assert {:ok, _} = Actor.send(ship, :dock, port: 7)
    eventually(fn -> match?({:ok, [_], _}, EntiaDB.scan(w.db, :ew_failure)) end)
    assert {:ok, [{_, _, %{"reason" => ":port_closed"}}], _} = EntiaDB.scan(w.db, :ew_failure)
    assert state(w, {:ship, "argo"}).port == nil
    assert {:ok, _} = Actor.send(ship, :dock, port: 8)
    eventually(fn -> state(w, {:ship, "argo"}).port == 8 end)
    assert {:ok, %{queued_messages: 0}} = EntiaDB.metrics(w.db)
    assert Actor.whereis(ship) == pid
  end

  test "a record listener can disappear before enqueue or before delivery", %{w: w, ship: ship} do
    :ok = EntiaDB.off_ready(w.db, :trader)
    assert :ok = Ship.welcome(ship, trader: "ada")
    assert {:ok, %{queued_messages: 0}} = EntiaDB.metrics(w.db)

    ada = %CitizenRecord{id: "ada"}
    {:ok, _} = EntiaDB.write(w.db, [Records.put_op(ada)])
    assert :ok = Ship.welcome(ship, trader: "ada")
    assert {:ok, %{queued_messages: 1}} = EntiaDB.metrics(w.db)
    {:ok, _} = EntiaDB.write(w.db, [Records.delete_op({CitizenRecord, "ada"})])
    {:ok, _} = EntiaWorld.Runtime.listen(w, :trader)

    eventually(fn -> match?({:ok, %{queued_messages: 0}}, EntiaDB.metrics(w.db)) end)
    assert {:ok, [], _} = EntiaDB.scan(w.db, :ew_failure)
    assert Records.get(w.db, CitizenRecord, "ada") == nil
  end

  test "a deleted resident record also drains stale listener mail on restart", ctx do
    %{w: w, ship: ship, tmp_dir: dir} = ctx
    :ok = EntiaDB.off_ready(w.db, :pilot)
    {:ok, _} = pilots(w, ada: nil)
    assert :ok = Ship.welcome(ship, pilot: "ada")
    assert {:ok, %{queued_messages: 1}} = EntiaDB.metrics(w.db)
    {:ok, _} = EntiaDB.write(w.db, [Records.delete_op({Pilot, "ada"})])
    :ok = EntiaWorld.close(w)

    {:ok, w} = EntiaWorld.create(HarbourWorld, path: Path.join(dir, "harbour.redb"))
    on_exit(fn -> if Process.alive?(w.owner), do: EntiaWorld.close(w) end)
    eventually(fn -> match?({:ok, %{queued_messages: 0}}, EntiaDB.metrics(w.db)) end)
    assert {:ok, [], _} = EntiaDB.scan(w.db, :ew_failure)
    assert Records.get(w.db, Pilot, "ada") == nil
  end

  test "actors that answer each other in one commit are stopped", %{w: w, ship: ship} do
    # The ship is busy with this very call.
    assert {:error, :recursive_actor_command} = Ship.ping(ship)
    assert state(w, {:ship, "argo"}).fuel == 10

    pilots(w, ada: "bob", bob: "ada")
    assert {:error, :reaction_loop} = Pilot.answer(%Pilot{id: "ada"}, %{}, as: "ada")
    assert Records.get(w.db, Pilot, "ada").duels == 0
    assert {:ok, _} = pilots(w, bob: nil)
    assert :ok = Pilot.answer(%Pilot{id: "ada"}, %{}, as: "ada")
    assert Records.get(w.db, Pilot, "bob").duels == 1
  end

  defp pilots(w, rivals) do
    Process.put(Pilot, w)
    rows = for {id, rival} <- rivals, do: %Pilot{id: to_string(id), rival: rival}
    EntiaDB.write(w.db, Enum.map(rows, &Records.put_op/1))
  end

  test "trusted code changes a record in its transaction and gets it back", %{w: w} do
    {:ok, _} = pilots(w, ada: nil)
    ada = Records.get(w.db, Pilot, "ada")
    assert {:error, :forbidden} = Pilot.duel(ada, %{}, as: "bob")

    assert {:ok, 2} =
             World.transaction(w, fn ->
               # The second call sees the first, whatever struct it is given.
               Pilot.duel!(ada)
               Pilot.duel!(ada).duels
             end)

    assert Records.get(w.db, Pilot, "ada").duels == 2
    assert Pilot.duel!(ada).duels == 3
    assert Records.get(w.db, Pilot, "ada").duels == 3

    assert_raise RuntimeError, ~r/refused duel: :not_found/, fn ->
      Pilot.duel!(%Pilot{id: "x"})
    end
  end

  test "a record is authorized for whoever asks", %{w: w} do
    ada = %CitizenRecord{id: "ada", gold: 1}
    {:ok, _} = EntiaDB.write(w.db, [Records.put_op(ada)])
    assert :ok = Trader.earn({w, {:trader, "trader:ada"}}, [gold: 2], as: :owner)
    assert {:error, :forbidden} = Trader.earn({w, {:trader, "trader:ada"}}, gold: 2)
    assert Records.get(w.db, CitizenRecord, "ada").gold == 3
  end

  test "a record without a world of its own asks for one" do
    assert_raise ArgumentError, ~r/world:/, fn ->
      Action.run(%CitizenRecord{id: "x"}, :earn, %{})
    end
  end

  test "a wrong declaration does not compile" do
    fort = fn type, body ->
      name = Module.concat(__MODULE__, "T#{System.unique_integer([:positive])}")

      Code.eval_string("""
      defmodule #{inspect(name)} do
        use EntiaWorld.Actor, type: #{inspect(type)}
        #{body}
      end
      defmodule #{inspect(name)}.World do
        use EntiaWorld.World
        actor #{inspect(name)}
      end
      """)
    end

    ok = "action run(_, ctx), do: ctx\n"
    fort.(:fort, ok <> "on :war, run: :run, at: :fort")

    assert_raise ArgumentError, ~r/unknown action/, fn ->
      fort.(:fort, ok <> "on :war, run: :hide, at: :f")
    end

    assert_raise ArgumentError, ~r/missing at/, fn -> fort.(:fort, ok <> "on :war, run: :run") end

    assert_raise ArgumentError, ~r/unknown actor/, fn ->
      fort.(:fort, ok <> "on :war, run: :run, at: :f, from: :orc")
    end

    assert_raise ArgumentError, ~r/resolve/, fn -> fort.(:fort, ok <> "settles String") end
    assert_raise ArgumentError, ~r/write action/, fn -> fort.(:fort, "action run, do: 1") end

    assert_raise ArgumentError, ~r/conflicting params for action run/, fn ->
      fort.(:fort, """
      action run(%{x: 0}, ctx), params: [x: :integer], do: ctx
      action run(_, ctx), params: [x: :string], do: ctx
      """)
    end
  end
end
