defmodule EntiaWorld.Runtime do
  @moduledoc false
  use GenServer
  require Logger
  alias EntiaDB, as: DB
  alias EntiaWorld.{Actor, Engine, Store, World}

  @lease_ms 120_000

  def activate(world, {type, _} = address) do
    case Actor.whereis(world, address) do
      nil -> start_worker(world, address, World.definition!(world, type).mode)
      pid -> {:ok, pid}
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

  def request(actor, request, retries \\ 1) do
    with {:ok, pid} <- Actor.activate(actor) do
      GenServer.call(pid, request, 15_000)
    end
  catch
    :exit, {reason, _} when reason in [:normal, :noproc] and retries > 0 ->
      request(actor, request, retries - 1)

    :exit, {reason, _} ->
      {:error, {:actor_exit, reason}}
  end

  def start_link({world, address} = args) do
    # Another activation can win while a crashed resident is restarting.
    # An ignored duplicate must not cause another supervisor restart.
    case GenServer.start_link(__MODULE__, args,
           hibernate_after: 500,
           name: Actor.via(world, address)
         ) do
      {:error, {:already_started, _}} -> :ignore
      result -> result
    end
  end

  @impl true
  def init({world, {type, id} = address}) do
    Process.flag(:trap_exit, true)

    case claim(world.db, {:actor, type, id}) do
      {:ok, lease} ->
        Process.send_after(self(), :ew_renew, div(@lease_ms, 2))
        module = World.definition!(world, type).module

        state = %{
          world: world,
          address: address,
          module: module,
          lease: lease,
          local: nil,
          deadline: nil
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
    case World.get(state.world, state.address) do
      {:ok, actor} ->
        local =
          if function_exported?(state.module, :handle_activate, 2),
            do: state.module.handle_activate(actor.state, Engine.context(actor, nil))

        active(%{state | local: local})

      {:error, :not_found} ->
        {:stop, :normal, state}

      {:error, reason} ->
        {:stop, reason, state}
    end
  end

  @impl true
  def handle_call(_, _, %{retired: true} = state), do: {:reply, {:error, :not_found}, state}

  def handle_call({:ew_dispatch, request}, from, state) do
    result = execute(state, request, nil)

    case result do
      {:ok, %{removal: nil} = ctx} ->
        state = touch(%{state | local: ctx.local})
        {:reply, Engine.response(result), state}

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
      {:reply, reply, touch(%{state | local: local})}
    else
      {:reply, {:error, :unhandled_call}, state}
    end
  end

  @impl true
  def handle_info(_, %{retired: true} = state), do: {:noreply, state}

  def handle_info({:entia_db, %DB.Message{lease: lease} = message}, %{lease: lease} = state) do
    case execute(state, Store.unpack(message), message) do
      {:ok, ctx} ->
        committed(state, ctx)

      {:rejected, reason} ->
        Logger.warning("Rejected work for #{inspect(state.address)} — #{inspect(reason)}")
        active(state)

      {:error, reason} ->
        {:stop, reason, state}
    end
  end

  def handle_info({:entia_db, _}, state), do: {:noreply, state}

  def handle_info(:ew_renew, state) do
    case DB.renew(state.lease, @lease_ms) do
      {:ok, _} ->
        Process.send_after(self(), :ew_renew, div(@lease_ms, 2))
        {:noreply, state}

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
    case execute(state, {:info, :info, info, nil}, nil) do
      {:ok, ctx} -> committed(state, ctx)
      {:error, _} -> {:noreply, state}
    end
  end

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

    if function_exported?(state.module, :handle_passivate, 1),
      do: state.module.handle_passivate(state.local)

    :ok
  end

  defp execute(state, request, message) do
    with {:ok, actor} <- World.get(state.world, state.address) do
      Engine.run(actor, request, state.lease, message, state.local)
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

  defp active(state), do: {:noreply, touch(state)}

  # Only one idle check is armed. Busy actors just move the deadline. The
  # GenServer may already be hibernating before the policy passivates it.
  defp touch(state) do
    ms = state.module.__actor__().idle_timeout
    if is_nil(state.deadline), do: Process.send_after(self(), :ew_idle, ms)
    %{state | deadline: now() + ms}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
