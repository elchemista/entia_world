defmodule EntiaWorld.ResidentTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.{Actor, World}
  alias Realm.Empire

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    opts = [path: Path.join(dir, "empire.redb")]
    {:ok, w} = EntiaWorld.create(Realm, opts)
    on_exit(fn -> if Process.info(w.owner), do: EntiaWorld.close(w) end)
    {:ok, empire} = World.create_actor(w, Empire, id: "ada")
    %{opts: opts, w: w, empire: empire}
  end

  test "OTP calls share a resident, including when there are no sessions", %{w: w, empire: a} do
    name = Actor.via(w, {:empire, "ada"})
    pid = GenServer.whereis(name)
    assert is_pid(pid)
    assert 0 == GenServer.call(name, :sessions)
    assert :ok == Actor.call(a, :join)
    assert :ok == Actor.call(a, :join)
    assert 1 == Actor.call(a, :sessions)
    parent = self()

    second =
      Task.async(fn ->
        :ok = GenServer.call(name, :join)
        send(parent, :connected)

        receive do
          :disconnect -> :ok
        end
      end)

    assert_receive :connected
    assert 2 == Actor.call(a, :sessions)
    tab = second.pid
    # The task and the empire are monitored by different processes.
    # Join the empire's DOWN before asking it for the next session count.
    :erlang.trace(pid, true, [:receive])
    send(tab, :disconnect)
    Task.await(second)
    assert_receive {:trace, ^pid, :receive, {:DOWN, _, :process, ^tab, :normal}}, 1_000
    :erlang.trace(pid, false, [:receive])
    assert 1 == Actor.call(a, :sessions)
    assert {:ok, ^a} = Actor.reload(a)
    assert {:error, :resident} == Actor.deactivate(a)
    assert ^pid = Actor.whereis(w, {:empire, "ada"})
    assert ^pid = EntiaDB.lease_owner(w.db, {:actor, :empire, "ada"})
  end

  test "supervision restores the same address without a command or queued mail", %{
    empire: a,
    w: w
  } do
    :ok = Actor.command(a, :collect, gold: 7)
    :ok = Actor.call(a, :join)
    name = Actor.via(a)
    pid = Actor.whereis(a)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    [{:undefined, next, :worker, _}] = DynamicSupervisor.which_children(w.supervisor)
    assert is_pid(next) and next != pid
    assert next == GenServer.whereis(name)
    assert 0 == GenServer.call(name, :sessions)
    assert next == EntiaDB.lease_owner(w.db, {:actor, :empire, "ada"})
    assert {:ok, %{state: %{gold: 7}}} = Actor.reload(a)
  end

  test "concurrent commands share a resident and every collection survives", %{empire: a} do
    pid = Actor.whereis(a)

    results =
      Task.async_stream(
        1..32,
        fn _ ->
          {:ok, worker} = Actor.activate(a)
          {worker, Actor.command(a, :collect, gold: 1)}
        end,
        max_concurrency: 8,
        timeout: :infinity
      )

    Enum.each(results, fn result -> assert {:ok, {^pid, :ok}} = result end)
    assert {:ok, %{state: %{gold: 32}}} = Actor.reload(a)
    assert 0 == Actor.call(a, :sessions)
  end

  test "retiring a batch of empires leaves their neighbors supervised", %{w: w, empire: a} do
    survivor = Actor.whereis(a)

    for id <- 1..10 do
      {:ok, other} = World.create_actor(w, Empire, id: id)
      pid = Actor.whereis(other)
      ref = Process.monitor(pid)
      assert :ok = World.remove_actor(w, Actor.address(other))
      assert_receive {:DOWN, ^ref, :process, ^pid, :shutdown}, 2_000
      assert is_nil(Actor.whereis(other))
    end

    assert %{active: 1} = DynamicSupervisor.count_children(w.supervisor)
    assert survivor == Actor.whereis(a)
    assert :ok = Actor.command(a, :collect, gold: 1)
  end

  test "an ordinary OTP stop also restarts a resident", %{empire: a, w: w} do
    name = Actor.via(a)
    pid = GenServer.whereis(name)
    :ok = GenServer.stop(pid)
    [{:undefined, next, :worker, _}] = DynamicSupervisor.which_children(w.supervisor)
    assert is_pid(next) and next != pid
    assert next == GenServer.whereis(name)
  end

  test "offline tribute is durable, sessions are local, removal is final", %{
    w: w,
    empire: a,
    opts: opts
  } do
    :ok = Actor.call(a, :join)
    {:ok, _} = Actor.send(a, :tribute, %{gold: 15}, after: 100)
    :ok = EntiaWorld.close(w)
    {:ok, reopened} = EntiaWorld.create(Realm, opts)
    on_exit(fn -> EntiaWorld.close(reopened) end)
    {:ok, empire} = World.get(reopened, Actor.address(a))
    pid = Actor.whereis(empire)
    assert is_pid(pid)
    assert 0 == GenServer.call(Actor.via(empire), :sessions)
    {:ok, sub} = Actor.subscribe(empire, fields: [:gold])
    {:ok, current} = Actor.reload(empire)

    if current.state.gold == 0 do
      assert_receive {:delta, id, _, [{:change, _, %{"gold" => 15}, _}]} when id == sub.id, 2_000
    end

    assert {:ok, %{state: %{gold: 15}}} = Actor.reload(empire)
    ref = Process.monitor(pid)
    assert :ok == World.remove_actor(reopened, Actor.address(empire))
    assert_receive {:DOWN, ^ref, :process, ^pid, :shutdown}
    assert [] == DynamicSupervisor.which_children(reopened.supervisor)
    assert {:error, :not_found} == Actor.activate(empire)
    assert nil == Actor.whereis(empire)
  end

  test "a resident ignores a passivation request from its idle policy", %{tmp_dir: dir} do
    {:ok, world} = EntiaWorld.create(Playground.Sandbox, path: Path.join(dir, "idle.redb"))
    on_exit(fn -> EntiaWorld.close(world) end)
    {:ok, resident} = World.create_actor(world, Playground.Resident, id: 2)
    pid = Actor.whereis(resident)
    ref = Process.monitor(pid)
    assert :ok = Actor.call(resident, {:report_idle, self()})
    assert_receive {:idle, ^pid}, 1_000
    _ = :sys.get_state(pid)
    refute_received {:DOWN, ^ref, :process, ^pid, _}
    assert pid == Actor.whereis(resident)
  end
end
