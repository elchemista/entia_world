defmodule EntiaWorld.RecordTest do
  use ExUnit.Case, async: true
  alias EntiaDB.Ecto, as: Records
  alias EntiaDB.Transaction
  alias EntiaWorld.{Actor, Record, World}
  alias Playground.{CitizenRecord, Lamp, RecordWorld}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    {:ok, w} = EntiaWorld.create(RecordWorld, path: Path.join(dir, "records.redb"))
    on_exit(fn -> if Process.alive?(w.owner), do: EntiaWorld.close(w) end)
    :ok = Records.prepare(w.db, CitizenRecord, indexes: [:city])
    %{w: w}
  end

  defp insert(w, fields) do
    World.transaction(w, fn ->
      Record.insert!(w, :citizen, struct(CitizenRecord, fields)).record
    end)
  end

  defp citizen(w, id) do
    {:ok, actor} = World.get(w, {:citizen, "citizen:" <> id})
    actor
  end

  test "commands change the record and keep the columns the actor does not own", %{w: w} do
    assert {:ok, %{id: "ada"}} = insert(w, id: "ada", city: "Turin", note: "kept")
    assert :ok = Actor.command(citizen(w, "ada"), :earn, gold: 5)
    assert %{gold: 5, note: "kept", city: "Turin"} = Records.get(w.db, CitizenRecord, "ada")
    assert {:ok, [%{id: "citizen:ada"}]} = World.find(w, type: :citizen, where: [city: "Turin"])
    assert {:error, :not_found} = World.get(w, {:citizen, "ada"})
  end

  test "a rule writes the relationship behind an alias only where the binding allows it", %{w: w} do
    {:ok, _} = insert(w, id: "ada", city: "Turin", note: "kept")
    assert citizen(w, "ada").state.home == "Turin"
    assert :ok = Actor.command(citizen(w, "ada"), :move, to: "Rome")
    assert %{city: "Rome"} = Records.get(w.db, CitizenRecord, "ada")

    assert {:error, :immutable_record_field} =
             Actor.command(citizen(w, "ada"), :boast, motto: "lost")

    assert %{note: "kept"} = Records.get(w.db, CitizenRecord, "ada")
  end

  test "a creation callback can change the new record, also before more commands", %{w: w} do
    assert {:ok, %{gold: 3}} =
             World.transaction(w, fn ->
               row = %CitizenRecord{id: "ada", city: "Turin"}
               Record.insert!(w, :citizen, row, %{gift: 3}).record
             end)

    assert %{gold: 3, city: "Turin"} = Records.get(w.db, CitizenRecord, "ada")

    assert {:ok, _} =
             World.transaction(w, fn ->
               Record.insert!(w, :citizen, %CitizenRecord{id: "bob"}, %{gift: 1})
               Actor.transition!(w, {:citizen, "citizen:bob"}, {:command, :earn, %{gold: 4}, nil})
             end)

    assert %{gold: 5} = Records.get(w.db, CitizenRecord, "bob")
  end

  test "an insert neither replaces a record nor hides it after a savepoint", %{w: w} do
    {:ok, _} = insert(w, id: "ada", gold: 7)
    assert {:error, _} = insert(w, id: "ada", gold: 0)

    assert {:ok, 7} =
             World.transaction(w, fn ->
               {:error, :undo} =
                 Transaction.savepoint(fn ->
                   Record.insert!(w, :citizen, %CitizenRecord{id: "ada"})
                   Transaction.rollback(:undo)
                 end)

               {:ok, [{row, _}]} = Records.read(w.db, CitizenRecord, ["ada"])
               row.gold
             end)

    assert {:error, :already_exists_or_removed} =
             World.transaction(w, fn ->
               Record.insert!(w, :citizen, %CitizenRecord{id: "eve"})
               Record.insert!(w, :citizen, %CitizenRecord{id: "eve"})
             end)
  end

  test "concurrent commands and transactions on one record lose no update", %{w: w} do
    {:ok, _} = insert(w, id: "ada")
    {:ok, _} = insert(w, id: "bob")
    [ada, bob] = for id <- ["ada", "bob"], do: citizen(w, id)

    work = fn
      i when rem(i, 2) == 0 ->
        Actor.command(ada, :earn, gold: 1)

      _ ->
        Actor.transaction(w, Actor.address(bob), fn ->
          Actor.command(bob, :earn, gold: 1)
          Actor.command(ada, :earn, gold: 1)
        end)
    end

    results = Task.async_stream(1..40, work, max_concurrency: 10, timeout: 60_000)
    assert Enum.reject(results, fn {:ok, r} -> r in [:ok, {:ok, :ok}] end) == []
    assert %{gold: 40} = Records.get(w.db, CitizenRecord, "ada")
    assert %{gold: 20} = Records.get(w.db, CitizenRecord, "bob")
  end

  test "an observer follows a viewer stored in a record", %{w: w} do
    {:ok, _} = insert(w, id: "ada")
    {:ok, _} = World.create_actor(w, Lamp, id: "near", x: 1, y: 0)
    {:ok, _} = World.create_actor(w, Lamp, id: "far", x: 101, y: 0)
    viewer = citizen(w, "ada")
    {:ok, view} = World.watch(w, as: viewer, radius: 5, type: :lamp)
    assert Map.keys(view.rows) == [{:lamp, "near"}]

    :ok = Actor.command(viewer, :walk, x: 100.0)
    assert_receive message, 1_000
    assert {:ok, view, events} = World.handle_watch(view, message)
    assert {:left, {:lamp, "near"}} in events
    assert Map.keys(view.rows) == [{:lamp, "far"}]
    World.unwatch(view)
  end
end
