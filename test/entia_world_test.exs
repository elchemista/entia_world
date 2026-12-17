defmodule EntiaWorldTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias EntiaDB, as: DB
  alias EntiaWorld.{Actor, World}
  alias Playground.{Beacon, Counter, Resident, Sandbox}

  @moduletag :tmp_dir

  defp open(opts, module \\ Sandbox) do
    assert {:ok, world} = EntiaWorld.create(module, opts)

    on_exit(fn ->
      if Process.info(world.owner), do: EntiaWorld.close(world)
    end)

    world
  end

  setup %{tmp_dir: dir} do
    opts = [path: Path.join(dir, "playground.redb"), id: 1, seed: 39, workers: 2]
    world = open(opts)
    {:ok, a} = World.create_actor(world, Counter, id: 1)
    %{world: world, a: a, opts: opts}
  end

  test "world identities isolate data, actors and mailboxes", %{world: w, a: a, opts: opts} do
    assert {:error, :already_open} = EntiaWorld.create(Sandbox, opts)
    other = open(Keyword.put(opts, :id, "1"))
    {:ok, second} = World.create_actor(other, Counter, id: 1, value: 20)
    assert {:ok, 2} = Actor.command(a, :add, amount: 1)
    assert {:ok, 22} = Actor.command(second, :add, amount: 1)
    assert Actor.whereis(a) != Actor.whereis(second)
    assert {:ok, [%{state: %{value: 2}}]} = World.find(w, type: :counter)
    assert {:error, :invalid_observer} = World.observe(w, as: second, radius: 10)
    assert {:ok, [%{state: %{value: 22}}]} = World.nearby(other, {0, 0}, radius: 0)
    :ok = EntiaWorld.close(w)

    assert {:error, :world_options_mismatch} =
             EntiaWorld.create(Sandbox, Keyword.put(opts, :seed, 40))

    reopened = open(Keyword.delete(opts, :seed))
    assert 39 == reopened.seed

    assert {:ok, %{state: %{value: 2, status: :visible, secret: %{enabled: true}}}} =
             World.get(reopened, {:counter, 1})
  end

  test "compile-time definition and runtime schema guard commands and creation", %{world: w, a: a} do
    assert {:error, :unknown_actor} = World.create_actor(w, Unregistered, id: 1)
    assert {:error, :already_exists_or_removed} = World.create_actor(w, Counter, id: 1)
    assert {:error, {:invalid_field, :x}} = World.create_actor(w, Beacon, id: 1, y: 1)
    assert {:error, {:unknown_field, :bad}} = World.create_actor(w, Counter, id: 2, bad: true)

    assert {:error, :non_persistent_data} =
             World.create_actor(w, Counter, id: 2, secret: %{pid: self()})

    assert {:error, :limit} = World.create_actor(w, Counter, id: 2, value: 501)
    assert {:error, :unknown_command} = Actor.command(a, :typo)
    assert {:error, {:invalid_param, :amount}} = Actor.command(a, :add, amount: "1")
    assert {:error, {:invalid_param, :amount}} = Actor.simulate(a, :add)
    assert {:error, :denied} = Actor.command(a, :move, x: 4)
    refute Map.has_key?(Actor.actions(a), :move)
    assert %{add: [params: [amount: :integer]], move: []} = Actor.actions(a, :owner)
    assert [{:sprite, "counter.png"}, {:animation, :moving, "move"}] == Actor.definition(a).visual
  end

  test "simulation, command, mailbox and OTP handler obey the same rules", %{a: a} do
    assert {:ok, %{state: %{value: 8}, now: 10}} = Actor.simulate(a, :add, [amount: 4], now: 10)
    assert nil == Actor.whereis(a)
    assert {:error, :limit} = Actor.simulate(a, :add, amount: 251)
    assert {:error, :limit} = Actor.command(a, :add, amount: 251)
    assert {:error, {:invalid_field, :value}} = Actor.command(a, :add, amount: -1)
    assert {:ok, ^a} = Actor.reload(a)
    assert {:ok, 500} = Actor.command(a, :add, amount: 250)
    pid = Actor.whereis(a)
    send(pid, :increment)
    _ = :sys.get_state(pid)
    assert {:ok, %{state: %{value: 500}}} = Actor.reload(a)
    assert {:ok, 498} = Actor.command(a, :add, amount: -1)
    send(pid, :increment)
    _ = :sys.get_state(pid)
    assert {:ok, %{state: %{value: 499}}} = Actor.reload(a)
  end

  test "concurrent callers use one lease and reload state", %{a: a, world: w} do
    results =
      1..100
      |> Task.async_stream(fn _ -> Actor.command(a, :add, amount: 1) end,
        max_concurrency: 20,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, {:ok, n}} -> n end)

    assert Enum.sort(results) == Enum.to_list(2..200//2)
    assert {:ok, %{state: %{value: 200, steps: 100}}} = Actor.reload(a)
    assert DB.lease_owner(w.db, {:actor, :counter, 1}) == Actor.whereis(a)

    assert {:error, %DB.Error{code: :lease_busy}} =
             DB.write(w.db, [{:patch, DB.object(:counter, 1), %{value: 0}}])
  end

  test "a killed recipient receives pending work once with a new lease", %{world: w, a: a} do
    {:ok, b} = World.create_actor(w, Counter, id: "b", value: 10)
    :ok = Actor.command(a, :register, pid: self())
    {:ok, sub} = Actor.subscribe(a, fields: [:value])
    assert :ok = Actor.command(b, :transfer, to: Actor.address(a), amount: 7)
    assert_receive {:received, pid}, 2_000
    assert {:ok, %{state: %{value: 3}}} = Actor.reload(b)
    assert {:ok, %{state: %{value: 0}}} = Actor.reload(a)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    assert_receive {:delta, id, _, [{:change, _, %{"value" => 7}, _}]} when id == sub.id, 3_000
    assert pid != Actor.whereis(a)
    assert {:ok, %{queued_messages: 0}} = DB.metrics(w.db)
    assert {:ok, %{state: %{value: 7}}} = Actor.reload(a)
  end

  test "a refused delivery is recorded and does not block the next message", %{world: w, a: a} do
    {:ok, sub} = Actor.subscribe(a, fields: [:value])

    logs =
      capture_log(fn ->
        {:ok, _} = Actor.send(a, :reject)
        {:ok, _} = Actor.send(a, :increment, amount: 3)

        assert_receive {:delta, id, _, [{:change, _, %{"value" => 3}, _}]} when id == sub.id,
                       3_000
      end)

    assert logs =~ "Rejected work"
    assert {:ok, [{_, %{"reason" => ":rejected"}}], _} = DB.snapshot(w.db, {:type, :ew_failure})
  end

  test "an unreachable destination rolls back the sender's state", %{a: a} do
    assert {:ok, 10} = Actor.command(a, :add, amount: 5)

    assert {:error, %DB.Error{code: :not_found}} =
             Actor.command(a, :transfer, to: {:counter, 999}, amount: 4)

    assert {:ok, %{state: %{value: 10}}} = Actor.reload(a)
  end

  test "local terms in nested messages are refused before delivery", %{a: actor, world: w} do
    for value <- [self(), make_ref(), fn -> :ok end] do
      payload = %{amount: 1, data: [%{origin: {:local, value}}]}
      assert {:error, :non_persistent_data} = Actor.send(actor, :increment, payload)
      assert {:error, :non_persistent_data} = Actor.event(actor, :tick, payload)
    end

    assert {:ok, %{queued_messages: 0}} = DB.metrics(w.db)
    assert is_nil(Actor.whereis(actor))
    assert {:ok, ^actor} = Actor.reload(actor)
  end

  test "a command immediately after deactivation resumes the saved actor", %{a: actor} do
    assert {:ok, 2} = Actor.command(actor, :add, amount: 1)

    for step <- 2..20 do
      previous = Actor.whereis(actor)
      :ok = Actor.deactivate(actor)
      assert is_nil(Actor.whereis(actor))
      assert Actor.command(actor, :add, amount: 1) == {:ok, step * 2}
      refute Actor.whereis(actor) == previous
    end
  end

  test "idle passivation releases the lease and a deadline wakes a fresh PID", %{a: a, world: w} do
    {:ok, sub} = Actor.subscribe(a, fields: [:value])
    :ok = Actor.command(a, :delay, ms: 500)
    pid = Actor.whereis(a)
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2_000
    assert DB.lease_owner(w.db, {:actor, :counter, 1}) == nil
    assert_receive {:delta, id, _, [{:change, _, %{"value" => 1}, _}]} when id == sub.id, 3_000
    assert pid != Actor.whereis(a)
  end

  test "removal rejects late mail and survives reopening", %{a: a, world: w, opts: opts} do
    :ok = Actor.command(a, :delay, ms: 60_000)
    assert {:error, :forbidden} = World.remove_actor(w, Actor.address(a), reason: :forbidden)
    assert :ok = World.remove_actor(w, Actor.address(a))
    assert :ok = World.remove_actor(w, Actor.address(a))
    assert {:error, %DB.Error{code: :not_found}} = Actor.send(a, :increment, amount: 1)
    assert {:ok, %{queued_messages: 0}} = DB.metrics(w.db)
    :ok = EntiaWorld.close(w)
    reopened = open(opts)
    assert {:error, :not_found} = World.get(reopened, {:counter, 1})
    assert {:error, :already_exists_or_removed} = World.create_actor(reopened, Counter, id: 1)
  end

  test "resident actors restart when a world reopens", %{world: w, opts: opts} do
    {:ok, resident} = World.create_actor(w, Resident, id: 2)
    assert is_pid(Actor.whereis(resident))
    :ok = EntiaWorld.close(w)
    reopened = open(opts)
    {:ok, next} = World.get(reopened, {:resident, 2})
    assert is_pid(Actor.whereis(next))
    {:ok, sub} = Actor.subscribe(next, fields: [:ticks])
    {:ok, _} = Actor.event(next, :tick, %{}, after: 50)
    assert_receive {:delta, id, _, [{:change, _, %{"ticks" => 1}, _}]} when id == sub.id, 2_000
  end

  test "old state is upgraded on read and persisted on the next command", %{world: w} do
    object = DB.object(:counter, "old")

    {:ok, _} =
      DB.write(w.db, [{:put, object, %{ew_version: 1, world_id: w.id, old_value: 21, steps: 3}}])

    assert {:ok, actor} = World.get(w, {:counter, "old"})
    assert actor.version == 2
    assert actor.state.value == 21
    assert {:ok, 23} = Actor.command(actor, :add, amount: 1)
    assert {:ok, row} = DB.get(w.db, object)
    assert %{"ew_version" => 2, "value" => 23, "steps" => 4} = row
    refute Map.has_key?(row, "old_value")
  end
end
