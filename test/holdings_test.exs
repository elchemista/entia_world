defmodule EntiaWorld.HoldingsTest do
  use ExUnit.Case, async: true
  alias EntiaDB, as: DB
  alias EntiaDB.Ecto, as: Records
  alias EntiaWorld.Holdings
  alias Playground.CitizenRecord, as: Citizen

  @moduletag :tmp_dir
  @selector {:group, :town, "Turin"}

  setup %{tmp_dir: dir} do
    {:ok, db} = DB.open(Path.join(dir, "town.redb"))
    {:ok, _, _} = DB.execute(db, "DEFINE GROUP town BY city FOR #{Records.type(Citizen)}, tree")
    put(db, id: "ada", gold: 1)
    put(db, id: "bob", gold: 2)
    {:ok, _} = DB.write(db, [{:put, DB.object(:tree, 1), %{"city" => "Turin"}}])
    held = Holdings.open(db, :turin, [{Citizen, &(&1.gold >= 0)}])
    {:ok, rows, revision} = DB.snapshot(db, @selector, delivery: :reference)
    :ok = Holdings.load(held, rows, revision)
    {:ok, _} = DB.subscribe(db, @selector, since: revision, delivery: :reference)
    %{db: db, held: held}
  end

  defp put(db, fields) do
    {:ok, rev} = DB.write(db, [Records.put_op(struct(Citizen, [city: "Turin"] ++ fields))])
    rev
  end

  defp next(held) do
    assert_receive {:delta, _, revision, changes}, 1_000
    Holdings.apply_changes(held, changes, revision)
  end

  defp gold(held), do: for(c <- Holdings.all(held, Citizen), do: {c.id, c.gold})

  test "follows entries, changes, exits and the filter", %{db: db, held: held} do
    assert Holdings.fetch(db, :turin) == held
    assert Holdings.fetch(db, :rome) == nil
    assert gold(held) == [{"ada", 1}, {"bob", 2}]
    rev = put(db, id: "ada", gold: 5)
    assert next(held) == [{Citizen, "ada"}]
    assert Holdings.revision(held) == rev
    put(db, id: "eve", gold: 9)
    assert next(held) == [{Citizen, "eve"}]
    put(db, id: "bob", gold: -1)
    assert next(held) == [{Citizen, "bob"}]
    put(db, id: "ada", gold: 5, city: "Rome")
    assert next(held) == [{Citizen, "ada"}]
    assert gold(held) == [{"eve", 9}]
    assert Holdings.get(held, Citizen, "eve").gold == 9
    # An object of another type is not held.
    {:ok, _} = DB.write(db, [{:put, DB.object(:tree, 2), %{"city" => "Turin"}}])
    assert next(held) == []
  end

  test "a derived value is computed once per change", %{db: db, held: held} do
    me = self()

    total = fn ->
      Holdings.derive(held, Citizen, :total, fn ->
        send(me, :computed)
        held |> Holdings.all(Citizen) |> Enum.sum_by(& &1.gold)
      end)
    end

    assert total.() == 3
    assert total.() == 3
    assert Task.await(Task.async(total)) == 3
    assert_received :computed
    refute_received :computed
    {:ok, _} = DB.write(db, [{:put, DB.object(:tree, 1), %{"city" => "Turin", "h" => 2}}])
    next(held)
    assert total.() == 3
    refute_received :computed
    put(db, id: "ada", gold: 10)
    next(held)
    assert total.() == 12
    assert_received :computed
    assert :ets.info(held.derived, :size) == 1
  end

  test "an announced commit is missing until it is applied", %{db: db, held: held} do
    assert Holdings.current?(held)
    rev = put(db, id: "ada", gold: 4)
    :ok = Holdings.touch(held, rev)
    :ok = Holdings.touch(held, rev - 1)
    refute Holdings.current?(held)
    next(held)
    assert Holdings.current?(held)
    refute Holdings.current?(held, rev + 1)
    # A commit that changed nothing held here.
    :ok = Holdings.touch(held, rev + 1)
    refute Holdings.current?(held)
    :ok = Holdings.advance(held, rev + 1)
    assert Holdings.current?(held)
  end

  test "a new snapshot drops what disappeared meanwhile", %{db: db, held: held} do
    {:ok, _} = DB.write(db, [Records.delete_op({Citizen, "ada"})])
    {:ok, rows, revision} = DB.snapshot(db, @selector, delivery: :reference)
    :ok = Holdings.load(held, rows, revision)
    assert gold(held) == [{"bob", 2}]
  end

  test "the number of derived values is a choice of the owner", %{db: db} do
    held = Holdings.open(db, :small, [Citizen], max_derived: 2)
    for n <- 1..5, do: assert(Holdings.derive(held, Citizen, n, fn -> n end) == n)
    assert :ets.info(held.derived, :size) <= 2
  end
end
