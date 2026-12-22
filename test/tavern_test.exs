defmodule EntiaWorld.TavernTest do
  @moduledoc "The library in a world with nothing in space: people, furniture and a kitchen."
  use ExUnit.Case, async: true
  alias EntiaWorld.World
  alias Tavern.{Cat, Chair, Dish, Guest, Kitchen, Room, Sitting}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    path = Path.join(dir, "tavern.redb")
    w = open(path)
    {:ok, _} = World.create_actor(w, Kitchen, id: "main", cooking_ms: 60)
    for {id, table} <- [a: "fire", b: "fire", c: "door"], do: chair(w, id, table)
    {:ok, ada} = World.create_actor(w, Guest, id: "ada")
    {:ok, bea} = World.create_actor(w, Guest, id: "bea")
    {:ok, cat} = World.create_actor(w, Cat, id: "miro")
    %{w: w, path: path, ada: ada, bea: bea, cat: cat}
  end

  defp open(path) do
    w = Tavern.open(path)
    on_exit(fn -> if Process.alive?(w.owner), do: EntiaWorld.close(w) end)
    w
  end

  defp chair(w, id, table), do: World.create_actor(w, Chair, id: to_string(id), table: table)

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

  test "guests and cats sit by the same rules, one to a chair", %{w: w, ada: ada, cat: cat} do
    assert :ok = Sitting.sit(cat, chair: "a")
    assert state(w, {:chair, "a"}).taken_by == "miro"
    assert {:error, :chair_taken} = Sitting.sit(ada, [chair: "a"], as: "ada")
    assert state(w, {:guest, "ada"})[:chair] == nil
    assert {:error, :already_sitting} = Sitting.sit(cat, chair: "b")
    assert {:error, :not_your_guest} = Sitting.sit(ada, [chair: "b"], as: "bea")

    assert :ok = Sitting.stand_up(cat)
    assert :ok = Sitting.sit(ada, [chair: "a"], as: "ada")
    assert state(w, {:chair, "a"}).taken_by == "ada"
  end

  test "two guests run for the last chair and one gets it", %{w: w, ada: ada, bea: bea} do
    results =
      [ada, bea]
      |> Enum.map(&Task.async(fn -> Sitting.sit(&1, [chair: "c"], as: &1.id) end))
      |> Task.await_many()

    assert :ok in results
    assert Enum.count(results, &(&1 == :ok)) == 1
    winner = state(w, {:chair, "c"}).taken_by
    assert state(w, {:guest, winner}).chair == "c"
  end

  test "an order is paid at once, cooked and served in its own time", %{w: w, ada: ada} do
    assert {:error, :sit_first} = Guest.order(ada, [dish: "stew", price: 4], as: "ada")
    :ok = Sitting.sit(ada, [chair: "a"], as: "ada")

    assert {:error, {:invalid_param, :price}} =
             Guest.order(ada, [dish: "stew", price: "4"], as: "ada")

    assert {:error, {:invalid_field, :coins}} =
             Guest.order(ada, [dish: "swan", price: 99], as: "ada")

    :ok = Guest.order(ada, [dish: "stew", price: 4], as: "ada")
    assert %{coins: 6, eaten: []} = state(w, {:guest, "ada"})
    eventually(fn -> state(w, {:guest, "ada"}).eaten == ["stew"] end)
    assert %{status: "completed", attempts: 1} = EntiaDB.Ecto.get(w.db, Dish, "main:1")
  end

  test "the fire keeps burning while the inn is closed", %{w: w, path: path, ada: ada} do
    :ok = Sitting.sit(ada, [chair: "a"], as: "ada")
    :ok = Guest.order(ada, [dish: "pie", price: 1], as: "ada")
    eventually(fn -> state(w, {:kitchen, "main"}).orders == 1 end)
    :ok = EntiaWorld.close(w)
    w = open(path)
    eventually(fn -> state(w, {:guest, "ada"}).eaten == ["pie"] end)
  end

  test "opening an older world indexes pending dishes without duplicating mail", ctx do
    %{w: w, path: path} = ctx

    dish = %Dish{
      id: "d",
      unique_key: "d",
      kitchen: "main",
      due_at: ~U[2030-01-01 00:00:00.000000Z]
    }

    actor = {:actor, :kitchen, "main"}
    payload = %{"of" => Dish.__schema__(:source), "id" => "d"}

    {:ok, _} =
      EntiaDB.write(w.db, [
        {:patch, EntiaDB.object(:ew_world, w.id), %{}, remove: [:deadline_index]},
        EntiaDB.Ecto.put_op(dish),
        {:send, actor, :deadline, payload, at: DateTime.to_unix(dish.due_at, :millisecond)}
      ])

    :ok = EntiaWorld.close(w)
    w = open(path)
    assert {:ok, %{queued_messages: 1}} = EntiaDB.metrics(w.db)
    assert :ok = World.remove_actor(w, {:kitchen, "main"})
    assert EntiaDB.Ecto.get(w.db, Dish, "d").status == "failed"
    assert {:ok, %{queued_messages: 0}} = EntiaDB.metrics(w.db)
  end

  test "a dish for somebody who left is thrown away", %{w: w, ada: ada} do
    :ok = Sitting.sit(ada, [chair: "a"], as: "ada")
    :ok = Guest.order(ada, [dish: "pie", price: 1], as: "ada")
    eventually(fn -> state(w, {:kitchen, "main"}).orders == 1 end)
    assert :ok = World.remove_actor(w, {:guest, "ada"}, as: :house)
    eventually(fn -> EntiaDB.Ecto.get(w.db, Dish, "main:1").status != "pending" end)
  end

  test "the room is read by table and the board is written only where it changed", ctx do
    %{w: w, ada: ada, cat: cat} = ctx
    room = start_supervised!({Room, w})
    seats = Room.directory(room)
    :ok = Sitting.sit(cat, chair: "a")
    :ok = Sitting.sit(ada, [chair: "c"], as: "ada")
    eventually(fn -> {Room.at(seats, "fire"), Room.at(seats, "door")} == {["miro"], ["ada"]} end)

    assert {%{purse: 20, on_the_fire: []}, [:on_the_fire, :purse]} = Room.board(room)
    assert {%{purse: 20}, []} = Room.board(room)

    # The cat moves: neither purse nor fire.
    :ok = Sitting.stand_up(cat)
    eventually(fn -> Room.at(seats, "fire") == [] end)
    assert {_, []} = Room.board(room)

    :ok = Guest.order(ada, [dish: "stew", price: 4], as: "ada")
    eventually(fn -> match?({%{purse: 16}, _}, Room.board(room)) end)
  end
end
