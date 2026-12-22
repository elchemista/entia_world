defmodule EntiaWorld.DeadlinesTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias EntiaDB.Ecto, as: Records
  alias EntiaWorld.{Actor, Deadlines, Inboxes, World}
  alias Playground.{CitizenRecord, FortWorld, Timer}

  @moduletag :tmp_dir
  @due ~U[2030-01-01 00:00:00.000000Z]

  setup %{tmp_dir: dir} do
    path = Path.join(dir, "fort.redb")
    w = open(path)
    {:ok, _} = World.create_actor(w, Playground.Fort, id: "north")
    {:ok, _} = EntiaDB.write(w.db, [Records.put_op(%CitizenRecord{id: "guard"})])
    %{w: w, path: path}
  end

  defp open(path) do
    {:ok, w} = EntiaWorld.create(FortWorld, path: path)
    on_exit(fn -> if Process.alive?(w.owner), do: EntiaWorld.close(w) end)
    :ok = Records.prepare(w.db, Timer, unique: [:unique_key])
    w
  end

  defp put(w, fields) do
    timer = struct!(Timer, Keyword.merge([id: "t", unique_key: "t", fort: "north"], fields))
    World.transaction(w, fn -> Deadlines.put(w, [timer]) end)
  end

  defp timer(w, id \\ "t"), do: Records.get(w.db, Timer, id)
  defp gold(w), do: Records.get(w.db, CitizenRecord, "guard").gold
  defp soon(ms), do: DateTime.add(DateTime.utc_now(), ms, :millisecond)

  defp eventually(check, left \\ 200) do
    cond do
      check.() -> :ok
      left == 0 -> flunk("condition not reached")
      true -> Process.sleep(10) && eventually(check, left - 1)
    end
  end

  test "wakes a sleeping actor at the instant and runs once", %{w: w} do
    assert :ignore = Inboxes.start_link(fn -> [{w, :fort}] end)
    # A second start, as after a supervisor restart, changes nothing.
    assert :ignore = Inboxes.start_link(fn -> [{w, :fort}] end)
    due = soon(150)
    {:ok, [_]} = put(w, due_at: due)
    assert Actor.whereis(w, {:fort, "north"}) == nil
    assert gold(w) == 0

    eventually(fn -> timer(w).status == "completed" end)
    refute DateTime.before?(DateTime.utc_now(), due)
    assert %{attempts: 1, retry_at: nil, last_error: nil} = timer(w)
    assert gold(w) == 1

    # A late duplicate finds it settled.
    assert {:ok, :over} = Deadlines.run(w, Timer, "t", @due)
    assert gold(w) == 1
    eventually(fn -> Actor.whereis(w, {:fort, "north"}) == nil end)
  end

  test "work that came due while the world was closed runs after it opens", %{w: w, path: path} do
    {:ok, [_]} = put(w, due_at: soon(50))
    :ok = EntiaWorld.close(w)
    Process.sleep(80)
    w = open(path)
    assert timer(w).status == "pending"
    assert :ignore = Inboxes.start_link(fn -> [{w, :fort}] end)
    eventually(fn -> timer(w).status == "completed" end)
    assert gold(w) == 1
  end

  test "a known key is never scheduled again, even when it is over", %{w: w} do
    twice = for id <- ["a", "b"], do: %Timer{id: id, unique_key: "k", fort: "north", due_at: @due}
    assert {:ok, [%{id: "a"}]} = World.transaction(w, fn -> Deadlines.put(w, twice) end)
    assert {:ok, []} = World.transaction(w, fn -> Deadlines.put(w, []) end)
    assert {:ok, :ok} = Deadlines.run(w, Timer, "a", @due)

    assert {:ok, [%{id: "a", status: "completed"}]} =
             put(w, id: "c", unique_key: "k", due_at: @due)

    assert timer(w, "c") == nil
  end

  test "a cancelled command leaves neither the record nor its message", %{w: w} do
    assert {:error, :changed_my_mind} =
             World.transaction(w, fn ->
               Deadlines.put(w, [%Timer{id: "t", unique_key: "t", fort: "north", due_at: @due}])
               EntiaDB.Transaction.rollback(:changed_my_mind)
             end)

    assert timer(w) == nil
    assert {:ok, [], _} = EntiaDB.scan(w.db, :ew_pending_deadlines)
  end

  test "removal after a restart cancels only the actor's outstanding work", %{w: w, path: path} do
    {:ok, _} = World.create_actor(w, Playground.Fort, id: "south")
    {:ok, [_]} = put(w, due_at: @due)
    {:ok, [_]} = put(w, id: "s", unique_key: "s", fort: "south", due_at: @due)
    {:ok, [_]} = put(w, id: "done", unique_key: "done", due_at: @due)
    assert {:ok, :ok} = Deadlines.run(w, Timer, "done", @due)
    :ok = EntiaWorld.close(w)
    w = open(path)

    assert {:ok, [_, _], _} = EntiaDB.scan(w.db, :ew_pending_deadlines)
    assert :ok = World.remove_actor(w, {:fort, "north"})
    assert %{status: "failed", last_error: ":destination_removed", attempts: 0} = timer(w)
    assert timer(w, "done").status == "completed"
    assert timer(w, "s").status == "pending"
    assert {:ok, :over} = Deadlines.run(w, Timer, "t", @due)
    assert gold(w) == 1
    assert {:ok, [_], _} = EntiaDB.scan(w.db, :ew_pending_deadlines)
    assert {:ok, %{queued_messages: 1}} = EntiaDB.metrics(w.db)
  end

  test "reindexing a custom handler closes old work for a removed actor", %{w: w} do
    old = %Timer{id: "t", unique_key: "t", fort: "north", due_at: @due}
    {:ok, _} = EntiaDB.write(w.db, [Records.put_op(old)])
    :ok = World.remove_actor(w, {:fort, "north"})
    assert :ok = Deadlines.reindex(w.db, [Timer])
    assert %{status: "failed", last_error: ":destination_removed"} = timer(w)
    assert :ok = Deadlines.reindex(w.db, [Timer])
    assert {:ok, [], _} = EntiaDB.scan(w.db, :ew_pending_deadlines)
  end

  test "a refusal undoes the effects, waits longer each time, then gives up", %{w: w} do
    {:ok, [_]} = put(w, due_at: @due, kind: "refuse")
    assert {:ok, :ok} = Deadlines.run(w, Timer, "t", @due)
    assert %{status: "pending", attempts: 1, last_error: ":gate_closed"} = timer(w)
    assert timer(w).retry_at == DateTime.add(@due, 60)
    assert timer(w).due_at == @due
    assert gold(w) == 0

    assert {:ok, :early} = Deadlines.run(w, Timer, "t", DateTime.add(@due, 59))
    assert timer(w).attempts == 1

    assert {:ok, :ok} = Deadlines.run(w, Timer, "t", DateTime.add(@due, 60))
    assert timer(w).retry_at == DateTime.add(@due, 180)
    assert {:ok, :ok} = Deadlines.run(w, Timer, "t", DateTime.add(@due, 180))
    assert %{status: "failed", attempts: 3} = timer(w)
    assert {:ok, [], _} = EntiaDB.scan(w.db, :ew_pending_deadlines)
    assert Records.get(w.db, CitizenRecord, "scribe").note == "t failed: :gate_closed"
    assert gold(w) == 0
    assert {:ok, :over} = Deadlines.run(w, Timer, "t", DateTime.add(@due, 999))
  end

  test "an exception is a refusal that names the exception", %{w: w} do
    {:ok, [_]} = put(w, due_at: @due, kind: "crash")
    log = capture_log(fn -> assert {:ok, :ok} = Deadlines.run(w, Timer, "t", @due) end)
    assert log =~ "a cannon misfired"
    assert %{status: "failed", last_error: "RuntimeError"} = timer(w)
    assert gold(w) == 0
  end

  test "a failed deadline can be revived, a pending one cannot", %{w: w} do
    {:ok, [pending]} = put(w, due_at: @due, kind: "crash")

    assert {:error, :deadline_not_failed} =
             World.transaction(w, fn -> Deadlines.revive(pending, @due) end)

    capture_log(fn -> Deadlines.run(w, Timer, "t", @due) end)
    failed = timer(w)
    {:ok, _} = EntiaDB.write(w.db, [Records.put_op(%{failed | kind: "pay", due_at: soon(0)})])
    at = soon(30)
    :ignore = Inboxes.start_link(fn -> [{w, :fort}] end)

    assert {:ok, %{attempts: 0, kind: "pay", last_error: nil}} =
             World.transaction(w, fn -> Deadlines.revive(failed, at) end)

    eventually(fn -> timer(w).status == "completed" end)

    assert {:error, :deadline_not_failed} =
             World.transaction(w, fn -> Deadlines.revive(failed, at) end)

    assert {:ok, :over} = Deadlines.run(w, Timer, "t", @due)
    assert gold(w) == 1
  end

  test "a message that comes early is replaced, not lost", %{w: w} do
    {:ok, [_]} = put(w, due_at: soon(200))

    assert {:ok, :early} =
             World.transaction(w, fn -> Deadlines.deliver(w, Timer, "t", soon(-60_000)) end)

    assert %{status: "pending", attempts: 0} = timer(w)
    :ignore = Inboxes.start_link(fn -> [{w, :fort}] end)
    eventually(fn -> timer(w).status == "completed" end)
    # Both messages arrived. The work ran once.
    Process.sleep(50)
    assert gold(w) == 1
  end

  test "an unknown family stops the start", %{w: w} do
    assert {:error, {:dragon, _}} = Inboxes.start_link(fn -> [{w, :dragon}] end)
  end
end
