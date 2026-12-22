defmodule EntiaWorld.Runtime do
  @moduledoc false
  use GenServer
  require Logger
  alias EntiaDB, as: DB
  alias EntiaDB.Transaction
  alias EntiaWorld.{Actor, Engine, Record, Store, World}

  @lease_ms 120_000
  @runtime_lease {__MODULE__, :lease}
  # Work that lost a race, as opposed to work that was refused.
  @conflicts [:lease_busy, :revision_conflict, :unique_conflict]
  # Two actors can prepare changes for each other. Give up early: the retry
  # runs after this process has served the other one.
  @prepare_ms 500
  @crash_attempts 3
  # An actor that never rests never hibernates. Drop what heavy work left behind.
  @large_heap 2 * 1024 * 1024

  def activate(world, {type, _} = address) do
    case Actor.whereis(world, address) do
      nil -> start_worker(world, address, World.definition!(world, type).mode)
      pid -> {:ok, pid}
    end
  end

  @doc "Wake an on-demand actor on durable deliveries, including after a restart."
  def listen(world, type) do
    DB.on_ready(world.db, type, fn {:actor, _, id} -> ensure(world, {type, id}) end)
  end

  def record_listener?(module) do
    not is_nil(Record.binding_for(module)) and
      Enum.any?(module.__actor__().listeners, fn {_, opts} -> !opts[:now] end)
  end

  def ensure(world, {type, _} = address, attrs \\ %{}) do
    record = Record.binding_for(World.definition!(world, type).module)
    pid = Actor.whereis(world, address)

    cond do
      pid -> {:ok, pid}
      record -> activate(world, address)
      true -> create_and_activate(world, address, attrs)
    end
  end

  defp create_and_activate(world, {type, id} = address, attrs) do
    result =
      with {:error, :not_found} <- World.get(world, address),
           do: Engine.create(world, type, id, attrs)

    case result do
      {:ok, _} -> activate(world, address)
      {:error, :already_exists_or_removed} -> activate(world, address)
      error -> error
    end
  end

  def transaction(world, address, operation, opts) do
    with {:ok, pid} <- ensure(world, address) do
      if pid == self(),
        do: transact(world, operation, opts),
        else: GenServer.call(pid, {:ew_transaction, operation, opts}, :infinity)
    end
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:error, {:actor_exit, reason}}
  end

  defp transact(world, operation, opts) do
    {after_commit, opts} = Keyword.pop(opts, :after_commit)

    result =
      World.transaction(
        world,
        fn ->
          Transaction.authorize(Process.get(@runtime_lease))
          operation.()
        end,
        opts
      )

    if after_commit && match?({:ok, _}, result), do: after_commit.()
    result
  end

  # Only persistent state participates in a caller-owned transaction.
  # An active native actor prepares under its own lease. Its local process
  # state is never published speculatively to the transaction coordinator.
  def stage(actor, request, opts) do
    now = opts[:now]

    cond do
      actor.record != nil or Actor.definition(actor).mode == :passive ->
        with {:ok, ctx} <-
               Engine.prepare(actor, request, Keyword.get(opts, :local, actor.data), now),
             do: Store.stage(actor, ctx, opts)

      Actor.whereis(actor) == self() ->
        {:error, :recursive_actor_command}

      true ->
        with {:ok, ctx, lease} <- prepare(actor, {:ew_prepare, request, now, actor.revision}),
             :ok <- Transaction.authorize(lease),
             do: Store.stage(actor, ctx, opts)
    end
  end

  defp prepare(actor, message) do
    case request(actor, message, 1, @prepare_ms) do
      {:error, {:actor_exit, :timeout}} ->
        {:error, %DB.Error{code: :lease_busy, phase: :execute, message: "actor is busy"}}

      result ->
        result
    end
  end

  defp start_worker(_, _, :passive), do: {:error, :passive}

  defp start_worker(world, address, mode) do
    restart = if mode == :resident, do: :permanent, else: :temporary
    spec = Supervisor.child_spec({__MODULE__, {world, address}}, restart: restart)

    case DynamicSupervisor.start_child(world.supervisor, spec) do
      :ignore ->
        case Actor.whereis(world, address) do
          nil -> {:error, :not_found}
          pid -> {:ok, pid}
        end

      result ->
        result
    end
  end

  def deactivate(actor) do
    cond do
      Actor.definition(actor).mode == :resident -> {:error, :resident}
      pid = Actor.whereis(actor) -> GenServer.stop(pid, :normal)
      true -> :ok
    end
  catch
    :exit, {:noproc, _} -> :ok
  end

  def call(actor, request), do: request(actor, {:ew_dispatch, request})

  def request(actor, request, retries \\ 1, timeout \\ 15_000) do
    with {:ok, pid} <- Actor.activate(actor) do
      GenServer.call(pid, request, timeout)
    end
  catch
    :exit, {reason, _} when reason in [:normal, :noproc] and retries > 0 ->
      request(actor, request, retries - 1, timeout)

    :exit, {reason, _} ->
      {:error, {:actor_exit, reason}}
  end

  def start_link({world, address} = args) do
    # Another activation can win while a crashed resident is restarting.
    # An ignored duplicate must not cause another supervisor restart.
    case GenServer.start_link(__MODULE__, args,
           hibernate_after: hibernate_after(world, address),
           name: Actor.via(world, address)
         ) do
      {:error, {:already_started, _}} -> :ignore
      result -> result
    end
  end

  # A resident rests by its own idle_timeout, which counts work and not the
  # renewals of its lease. Waking up costs a new heap: do not nap between clicks.
  defp hibernate_after(world, {type, _}) do
    if World.definition!(world, type).mode == :resident, do: :infinity, else: 500
  end

  @impl true
  def init({world, {type, id} = address}) do
    Process.flag(:trap_exit, true)

    case claim(world.db, {:actor, type, id}) do
      {:ok, lease} ->
        Process.put(@runtime_lease, lease)
        Process.send_after(self(), :ew_renew, div(@lease_ms, 2))
        module = World.definition!(world, type).module

        state = %{
          world: world,
          address: address,
          module: module,
          lease: lease,
          large: @large_heap,
          local: nil,
          deadline: nil,
          failed: nil,
          retrying: 0
        }

        {:ok, state, {:continue, :activate}}

      {:error, %DB.Error{code: :not_found}} ->
        :ignore

      {:error, reason} ->
        {:stop, reason}
    end
  end

  # A supervisor restart can race the DB partition's monitor of the old PID.
  defp claim(db, key) do
    case DB.claim(db, key, self(), ttl: @lease_ms) do
      {:error, %DB.Error{code: :lease_busy}} = error ->
        if DB.lease_owner(db, key), do: error, else: DB.claim(db, key, self(), ttl: @lease_ms)

      result ->
        result
    end
  end

  @impl true
  def handle_continue(:activate, state) do
    case inbox_actor(state) do
      {:ok, actor} ->
        if actor.record do
          Registry.register(
            EntiaWorld.Registry,
            {:record, state.world.db, Store.identity(actor)},
            state.address
          )
        end

        active(%{state | local: activate_local(state.module, actor)})

      {:error, :not_found} ->
        # A listener's record may disappear between enqueue and activation.
        # Let the worker consume stale mail without running an activation callback.
        if record_listener?(state.module),
          do: active(Map.put(state, :missing, true)),
          else: {:stop, :normal, state}

      {:error, reason} ->
        {:stop, reason, state}
    end
  end

  # The caller already has its answer.
  def handle_continue(:collect, state), do: {:noreply, collect(state)}

  # A resident restarts at once. Slow down one that cannot start, so that it
  # does not use up the restart budget shared with every other actor.
  defp activate_local(module, actor) do
    if function_exported?(module, :handle_activate, 2),
      do: module.handle_activate(actor.state, Engine.context(actor, nil))
  rescue
    error ->
      Process.sleep(200)
      reraise error, __STACKTRACE__
  end

  @impl true
  def handle_call(_, _, %{retired: true} = state), do: {:reply, {:error, :not_found}, state}

  def handle_call({:ew_transaction, operation, opts}, from, state),
    do: coordinate(state, {operation, opts, from}, 0)

  def handle_call({:ew_prepare, request, now, revision}, _, state) do
    result = guarded(state, fn -> prepare_change(state, request, now, revision) end)
    {:reply, result, touch(state), {:continue, :collect}}
  end

  def handle_call({:ew_dispatch, request}, from, state) do
    result = guarded(state, fn -> execute(state, request) end)

    case result do
      {:ok, %{removal: nil} = ctx} ->
        state = touch(%{state | local: ctx.local})
        {:reply, Engine.response(result), state, {:continue, :collect}}

      {:ok, _} ->
        next = retire(state)
        GenServer.reply(from, Engine.response(result))
        next

      {:error, :not_found} ->
        {:stop, :normal, result, state}

      {:error, %DB.Error{code: :lease_expired}} ->
        {:stop, :lease_expired, result, state}

      error ->
        {:reply, error, state}
    end
  end

  def handle_call(request, from, state) do
    if function_exported?(state.module, :handle_call, 3) do
      {:reply, reply, local} = state.module.handle_call(request, from, state.local)
      {:reply, reply, touch(%{state | local: local}), {:continue, :collect}}
    else
      {:reply, {:error, :unhandled_call}, state}
    end
  end

  @impl true
  def handle_info(_, %{retired: true} = state), do: {:noreply, state}

  def handle_info({:entia_db, %DB.Message{lease: lease} = message}, %{lease: lease} = state) do
    case guarded(state, fn -> deliver(state, message) end) do
      {:ok, ctx} ->
        committed(%{state | failed: nil}, ctx)

      {:rejected, reason} ->
        rejected(state, reason)

      # Later mail waits for this message, so a retry keeps the order.
      {:error, %DB.Error{code: code}} when code in @conflicts ->
        redeliver(state, message)

      {:error, {:actor_exit, {reason, _}}} ->
        if attempts(state, message) + 1 < @crash_attempts,
          do: redeliver(state, message),
          else: abandon(state, message, reason)

      {:error, reason} ->
        {:stop, reason, state}
    end
  end

  def handle_info({:ew_transaction, work, attempt}, state),
    do: coordinate(%{state | retrying: state.retrying - 1}, work, attempt)

  def handle_info({:entia_db, _}, state), do: {:noreply, state}

  def handle_info(:ew_renew, state) do
    case DB.renew(state.lease, @lease_ms) do
      {:ok, _} ->
        Process.send_after(self(), :ew_renew, div(@lease_ms, 2))
        # No idle check pending means that the actor was resting.
        if is_nil(state.deadline),
          do: {:noreply, state, :hibernate},
          else: {:noreply, state}

      {:error, reason} ->
        {:stop, reason, state}
    end
  end

  def handle_info(:ew_idle, state) do
    remaining = state.deadline - now()

    if remaining > 0 do
      Process.send_after(self(), :ew_idle, remaining)
      {:noreply, state}
    else
      idle(%{state | deadline: nil})
    end
  end

  def handle_info(info, state) do
    case execute(state, {:info, :info, info, nil}) do
      {:ok, ctx} -> committed(state, ctx)
      {:error, :not_found} -> {:stop, :normal, state}
      {:error, _} -> {:noreply, state}
    end
  end

  # Between attempts the process serves its mailbox, including changes that the
  # other side of the conflict may need from this very actor.
  defp coordinate(state, {operation, opts, from} = work, attempt) do
    limit = opts[:retries] || state.world.transaction_options[:retries] || 0
    once = Keyword.put(opts, :retries, 0)

    case guarded(state, fn -> transact(state.world, operation, once) end) do
      {:error, %DB.Error{code: code}} when code in @conflicts and attempt < limit ->
        Process.send_after(self(), {:ew_transaction, work, attempt + 1}, backoff(attempt))
        active(%{state | retrying: state.retrying + 1})

      result ->
        GenServer.reply(from, result)
        active(state)
    end
  end

  defp prepare_change(state, request, now, revision) do
    with {:ok, actor} <- World.get(state.world, state.address),
         true <- actor.revision == revision,
         {:ok, ctx} <- Engine.prepare(actor, request, state.local, now) do
      if ctx.local === state.local and is_nil(ctx.removal),
        do: {:ok, %{ctx | local: nil}, state.lease},
        else: {:error, :non_transactional_local_change}
    else
      false -> {:error, %DB.Error{code: :revision_conflict, message: "actor changed"}}
      error -> error
    end
  end

  # A failing handler must not take the process down: its restarts count
  # against the supervisor of every actor in the world.
  defp guarded(state, work) do
    work.()
  catch
    kind, reason ->
      Logger.error(
        "Actor #{inspect(state.address)} failed: " <>
          Exception.format(kind, reason, __STACKTRACE__)
      )

      {:error, {:actor_exit, {reason, __STACKTRACE__}}}
  end

  defp attempts(%{failed: {id, count}}, %{id: id}), do: count
  defp attempts(_, _), do: 0

  defp redeliver(state, message) do
    count = attempts(state, message)
    Process.send_after(self(), {:entia_db, message}, backoff(count))
    active(%{state | failed: {message.id, count + 1}})
  end

  defp abandon(state, message, reason) do
    case Store.reject(message, reason) do
      {:ok, _} -> rejected(state, reason)
      {:error, error} -> {:stop, error, state}
    end
  end

  defp rejected(state, reason) do
    Logger.warning("Rejected work for #{inspect(state.address)} — #{inspect(reason)}")
    active(%{state | failed: nil})
  end

  defp backoff(attempt) do
    delay = min(500, 10 * Integer.pow(2, min(attempt, 6)))
    delay + :rand.uniform(delay)
  end

  # Work waiting for another attempt still has a caller or a message to answer.
  defp idle(%{retrying: count, failed: failed} = state) when count > 0 or failed != nil,
    do: active(state)

  defp idle(%{missing: true} = state), do: retire(state)

  defp idle(state) do
    action =
      if function_exported?(state.module, :handle_idle, 1),
        do: state.module.handle_idle(state.local),
        else: :passivate

    resident = state.module.__actor__().mode == :resident

    case action do
      :passivate when resident -> {:noreply, state, :hibernate}
      :hibernate -> {:noreply, state, :hibernate}
      :passivate -> {:stop, :normal, state}
      :wait -> active(state)
    end
  end

  @impl true
  def terminate(_, state) do
    DB.release(state.lease)

    if not Map.has_key?(state, :missing) and
         function_exported?(state.module, :handle_passivate, 1),
       do: state.module.handle_passivate(state.local)

    :ok
  end

  defp execute(state, {kind, _, _, _} = request) when kind in [:command, :start] do
    if Record.binding_for(state.module) do
      World.transaction(state.world, fn ->
        Transaction.authorize(state.lease)
        ctx = Actor.transition!(state.world, state.address, request)
        %{ctx | local: state.local}
      end)
    else
      execute_native(state, request, nil)
    end
  end

  defp execute(state, request), do: execute_native(state, request, nil)

  defp deliver(state, message) do
    request = Store.unpack(message)

    result =
      if atomic_mail?(state.module, request) do
        delivery(state, request, message)
      else
        execute_native(state, request, message)
      end

    # A synchronous listener can refuse while staging the outbox, after
    # prepare succeeded. Only acknowledge a refusal once the attempt rolled back.
    case result do
      {:error, %DB.Error{code: :not_found}} -> reject(message, :destination_removed)
      {:error, %DB.Error{}} -> result
      {:error, {:actor_exit, _}} -> result
      {:error, reason} -> reject(message, reason)
      other -> other
    end
  end

  # A record listener checks existence and acknowledges the event in one commit.
  defp atomic_mail?(module, {:command, _, _, _}),
    do: not is_nil(Record.binding_for(module)) or :atomic_mail in module.__actor__().traits

  defp atomic_mail?(module, _), do: :atomic_mail in module.__actor__().traits

  defp reject(message, reason) do
    with {:ok, _} <- Store.reject(message, reason), do: {:rejected, reason}
  end

  defp execute_native(state, request, message) do
    with {:ok, actor} <- inbox_actor(state) do
      Engine.run(actor, request, state.lease, message, state.local)
    end
  end

  # Enlist the handler before it touches any other actors. A failed
  # attempt leaves the delivery pending, including when a lease expires.
  defp delivery(state, request, message) do
    World.transaction(
      state.world,
      fn ->
        Transaction.authorize(state.lease)
        Transaction.stage({:ack, message})

        with {:ok, actor} <- recipient(state, request),
             {:ok, ctx} <- Engine.prepare(actor, request, state.local),
             {:ok, saved} <- Store.stage(actor, ctx, []) do
          saved
        else
          :gone -> %{removal: nil, local: state.local}
          {:error, reason} -> Transaction.rollback(reason)
        end
      end,
      retries: 0
    )
  end

  defp recipient(state, {:command, _, _, _}) do
    case World.get(state.world, state.address) do
      {:error, :not_found} -> :gone
      result -> result
    end
  end

  defp recipient(state, _), do: inbox_actor(state)

  defp inbox_actor(state) do
    case World.get(state.world, state.address) do
      {:error, :not_found} = error ->
        # A detached inbox can outlive its record. Its handler may settle
        # stale mail, but cannot recreate the record.
        if :detached_inbox in state.module.__actor__().traits do
          {type, id} = state.address
          spec = state.module.__actor__()

          {:ok,
           %Actor{
             type: type,
             id: id,
             world: state.world,
             version: spec.version,
             revision: 0,
             state: EntiaWorld.Definition.defaults(spec.fields)
           }}
        else
          error
        end

      result ->
        result
    end
  end

  defp committed(state, %{removal: nil, local: local}), do: active(%{state | local: local})
  defp committed(state, _), do: retire(state)

  # An intentional deletion must remove the permanent child from supervision.
  # Calling terminate_child from that child would deadlock. Let the world do it.
  defp retire(state) do
    if state.module.__actor__().mode == :resident do
      {:via, Registry, {registry, key}} = Actor.via(state.world, state.address)
      Registry.unregister(registry, key)
      send(state.world.owner, {:retire, self()})
      {:noreply, Map.put(state, :retired, true)}
    else
      {:stop, :normal, state}
    end
  end

  defp active(state), do: {:noreply, state |> touch() |> collect()}

  # Records live in ETS and in the database, so a large heap is mostly garbage.
  # When it is not, wait until it doubles instead of collecting after each message.
  defp collect(state) do
    if memory() >= state.large do
      :erlang.garbage_collect()
      %{state | large: max(@large_heap, 2 * memory())}
    else
      state
    end
  end

  defp memory do
    {:memory, bytes} = Process.info(self(), :memory)
    bytes
  end

  # Only one idle check is armed. Busy actors just move the deadline. The
  # GenServer may already be hibernating before the policy passivates it.
  defp touch(state) do
    ms = state.module.__actor__().idle_timeout
    if is_nil(state.deadline), do: Process.send_after(self(), :ew_idle, ms)
    %{state | deadline: now() + ms}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
