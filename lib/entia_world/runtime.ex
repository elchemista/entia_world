defmodule EntiaWorld.Runtime do
  @moduledoc false
  use GenServer
  require Logger
  alias EntiaDB, as: DB
  alias EntiaWorld.{Actor, Engine, Store, World}

  @lease_ms 120_000

  # The :via lookup also checks liveness while Registry cleans up a stopped worker.
  def whereis(world, address), do: GenServer.whereis(via(world, address))

  defp via(world, address), do: {:via, Registry, {EntiaWorld.Registry, {world.db, address}}}

  def activate(world, {type, _} = address) do
    case whereis(world, address) do
      nil ->
        case World.definition!(world, type).mode do
          :passive ->
            {:error, :passive}

          mode ->
            restart = if mode == :resident, do: :transient, else: :temporary
            spec = Supervisor.child_spec({__MODULE__, {world, address}}, restart: restart)

            case DynamicSupervisor.start_child(world.supervisor, spec) do
              {:error, {:already_started, pid}} -> {:ok, pid}
              result -> result
            end
        end

      pid ->
        {:ok, pid}
    end
  end

  def deactivate(actor) do
    case Actor.whereis(actor) do
      nil -> :ok
      pid -> GenServer.stop(pid, :normal)
    end
  catch
    :exit, {:noproc, _} -> :ok
  end

  def call(actor, request, retries \\ 1) do
    with {:ok, pid} <- Actor.activate(actor) do
      GenServer.call(pid, request, 15_000)
    end
  catch
    :exit, {reason, _} when reason in [:normal, :noproc] and retries > 0 ->
      call(actor, request, retries - 1)

    :exit, {reason, _} ->
      {:error, {:actor_exit, reason}}
  end

  def start_link({world, address} = args) do
    GenServer.start_link(__MODULE__, args,
      hibernate_after: 500,
      name: via(world, address)
    )
  end

  @impl true
  def init({world, {type, id} = address}) do
    Process.flag(:trap_exit, true)

    case DB.claim(world.db, {:actor, type, id}, self(), ttl: @lease_ms) do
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

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_continue(:activate, state) do
    if function_exported?(state.module, :handle_activate, 2) do
      with {:ok, actor} <- World.get(state.world, state.address) do
        local = state.module.handle_activate(actor.state, Engine.context(actor, nil))
        active(%{state | local: local})
      else
        {:error, reason} -> {:stop, reason, state}
      end
    else
      active(state)
    end
  end

  @impl true
  def handle_call(request, _, state) do
    result = execute(state, request, nil)

    case result do
      {:ok, %{removal: nil} = ctx} ->
        state = touch(%{state | local: ctx.local})
        {:reply, Engine.response(result), state}

      {:ok, _} ->
        {:stop, :normal, Engine.response(result), state}

      {:error, :not_found} ->
        {:stop, :normal, result, state}

      {:error, %DB.Error{code: :lease_expired}} ->
        {:stop, :lease_expired, result, state}

      error ->
        {:reply, error, state}
    end
  end

  @impl true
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
      cond do
        function_exported?(state.module, :handle_idle, 1) -> state.module.handle_idle(state.local)
        state.module.__actor__().mode == :resident -> :hibernate
        true -> :passivate
      end

    case action do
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
  defp committed(state, _), do: {:stop, :normal, state}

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
