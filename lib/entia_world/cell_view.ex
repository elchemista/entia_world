defmodule EntiaWorld.CellView do
  @moduledoc """
  One shared public picture of a grid cell, for every client looking at it.

  A process computes the picture once per change. Readers take the snapshot
  or the changes after their own version from ETS. Bursts coalesce: a busy
  cell publishes at most ten times a second. The process stops when nobody
  has read the cell for a minute, or for `idle_ms/0` if the module defines it.

  A cursor is `{epoch, version}`. The epoch identifies one run of the process
  and the version follows the revision of the database. `changes/5` returns
  the changes since a recent cursor and the full snapshot for any other.
  """
  use GenServer, restart: :transient

  @type scope :: term()
  @type key :: String.t()
  @type packet :: %{
          required(:cell_id) => key(),
          required(:epoch) => String.t(),
          required(:version) => EntiaDB.revision(),
          optional(atom()) => term()
        }

  @doc "Compute the content of a cell and the revision it was read at. `previous` is `nil` at first."
  @callback load(scope(), key(), previous :: packet() | nil) ::
              {:ok, map(), EntiaDB.revision()} | {:error, term()}
  @callback diff(before :: packet(), packet()) :: map()
  @doc "Merge consecutive changes, oldest first."
  @callback merge([map()]) :: {:ok, map()} | {:error, term()}
  @doc "Smaller form for readers that only need part of the content."
  @callback compact(packet()) :: map()
  @doc "Deliver `{:cell_delta, map}` or `{:cell_repair, key}` to the clients of a cell."
  @callback publish(scope(), key(), tuple()) :: term()
  @doc "The DynamicSupervisor that owns the cells of a scope."
  @callback supervisor(scope()) :: GenServer.server()
  @callback idle_ms() :: pos_integer()
  @optional_callbacks idle_ms: 0

  @idle 60_000
  @quiet_ms 20
  @busy_ms 100
  @history 64

  @doc "The current picture, computed on first use."
  @spec snapshot(module(), scope(), key()) :: {:ok, packet()} | {:error, term()}
  def snapshot(module, scope, key), do: read(module, scope, key, :snapshot)

  @doc "The compact form of the current picture."
  @spec compact(module(), scope(), key()) :: {:ok, map()} | {:error, term()}
  def compact(module, scope, key), do: read(module, scope, key, :compact)

  @doc "Changes since a cursor. `nil` when there are none."
  @spec changes(module(), scope(), key(), String.t(), non_neg_integer()) ::
          {:ok, map() | nil} | {:snapshot, packet()} | {:error, term()}
  def changes(module, scope, key, epoch, version) do
    with {:ok, packet} <- snapshot(module, scope, key) do
      cond do
        packet.epoch == epoch and packet.version == version -> {:ok, nil}
        packet.epoch == epoch -> since(module, scope, key, packet, version)
        true -> {:snapshot, packet}
      end
    end
  end

  defp idle(module),
    do: if(function_exported?(module, :idle_ms, 0), do: module.idle_ms(), else: @idle)

  @doc "Cells with a running process."
  @spec open(module(), scope()) :: [key()]
  def open(module, scope) do
    pattern = {{{__MODULE__, module, scope, :"$1"}, :_, :_}, [], [:"$1"]}
    Registry.select(EntiaWorld.Registry, [pattern])
  end

  @doc "Tell running cells that their content may have changed. Never starts one."
  @spec refresh(module(), scope(), [key()]) :: :ok
  def refresh(module, scope, keys) do
    for key <- keys, {pid, _} <- lookup(module, scope, key), do: GenServer.cast(pid, :refresh)
    :ok
  end

  @doc false
  def start_link({module, scope, key} = args) do
    name = {:via, Registry, {EntiaWorld.Registry, {__MODULE__, module, scope, key}}}
    GenServer.start_link(__MODULE__, args, name: name, hibernate_after: 5_000)
  end

  defp lookup(module, scope, key),
    do: Registry.lookup(EntiaWorld.Registry, {__MODULE__, module, scope, key})

  # Hits never enter the mailbox of the cell.
  defp read(module, scope, key, form) do
    with [{_, %{table: table, seen: seen}}] <- lookup(module, scope, key),
         [{_, packet}] <- :ets.lookup(table, form) do
      :atomics.put(seen, 1, now())
      {:ok, packet}
    else
      _ -> request(module, scope, key, form)
    end
  rescue
    # The cell stopped between the two reads.
    ArgumentError -> request(module, scope, key, form)
  end

  defp request(module, scope, key, form) do
    with {:ok, pid} <- start(module, scope, key), do: GenServer.call(pid, {:read, form})
  catch
    :exit, _ -> {:error, :cell_unavailable}
  end

  defp start(module, scope, key) do
    case DynamicSupervisor.start_child(
           module.supervisor(scope),
           {__MODULE__, {module, scope, key}}
         ) do
      {:error, {:already_started, pid}} -> {:ok, pid}
      other -> other
    end
  end

  defp since(module, scope, key, packet, version) do
    with [{_, %{table: table}}] <- lookup(module, scope, key),
         pattern = [{{{:delta, :"$1"}, :"$2"}, [{:>, :"$1", version}], [:"$2"]}],
         [%{from_version: ^version} | _] = deltas <- :ets.select(table, pattern),
         {:ok, delta} <- module.merge(deltas) do
      {:ok, delta}
    else
      _ -> {:snapshot, packet}
    end
  rescue
    ArgumentError -> {:snapshot, packet}
  end

  @impl true
  def init({module, scope, key}) do
    table = :ets.new(__MODULE__, [:ordered_set, :protected, :compressed, read_concurrency: true])
    seen = :atomics.new(1, signed: true)
    :atomics.put(seen, 1, now())

    {_, _} =
      Registry.update_value(EntiaWorld.Registry, {__MODULE__, module, scope, key}, fn _ ->
        %{table: table, seen: seen}
      end)

    Process.send_after(self(), :idle, idle(module))
    epoch = Base.url_encode64(:crypto.strong_rand_bytes(12))

    {:ok,
     %{
       module: module,
       scope: scope,
       key: key,
       table: table,
       seen: seen,
       epoch: epoch,
       timer: nil,
       published: now() - @busy_ms
     }}
  end

  @impl true
  def handle_call({:read, form}, _, s) do
    :atomics.put(s.seen, 1, now())

    # A pending refresh hides both forms, so a reader never gets stale content.
    with [] <- :ets.lookup(s.table, form),
         {:ok, s} <- compute(s) do
      {:reply, {:ok, :ets.lookup_element(s.table, form, 2)}, s}
    else
      [{_, packet}] -> {:reply, {:ok, packet}, s}
      {:error, _} = error -> {:reply, error, s}
    end
  end

  @impl true
  def handle_cast(:refresh, s) do
    # Keep the last content aside to compare with.
    for {_, packet} <- :ets.take(s.table, :snapshot), do: :ets.insert(s.table, {:last, packet})
    :ets.delete(s.table, :compact)
    {:noreply, schedule(s)}
  end

  @impl true
  def handle_info(:compute, s) do
    case compute(%{s | timer: nil}) do
      {:ok, s} ->
        {:noreply, s}

      {:error, _} ->
        s.module.publish(s.scope, s.key, {:cell_repair, s.key})
        {:noreply, %{s | timer: nil}}
    end
  end

  def handle_info(:idle, s) do
    case idle(s.module) - (now() - :atomics.get(s.seen, 1)) do
      left when left <= 0 -> {:stop, :normal, s}
      left -> {:noreply, tap(s, fn _ -> Process.send_after(self(), :idle, left) end)}
    end
  end

  def handle_info(_, s), do: {:noreply, s}

  defp schedule(%{timer: nil} = s) do
    # A quiet cell answers at once, a busy one waits for its next slot.
    delay = max(@quiet_ms, s.published + @busy_ms - now())
    %{s | timer: Process.send_after(self(), :compute, delay)}
  end

  defp schedule(s), do: s

  defp compute(%{table: table} = s) do
    old = :ets.lookup_element(table, :last, 2, nil)

    with {:ok, content, revision} <- s.module.load(s.scope, s.key, old) do
      if s.timer, do: Process.cancel_timer(s.timer)
      cursor = %{cell_id: s.key, epoch: s.epoch}
      # The cell may be computed twice at one revision, when the frame follows its bodies.
      version = if old, do: max(revision, old.version + 1), else: revision
      packet = content |> Map.merge(cursor) |> Map.put(:version, version)

      s = %{s | timer: nil}

      cond do
        is_nil(old) ->
          store(s, packet)
          {:ok, s}

        Map.delete(old, :version) == Map.delete(packet, :version) ->
          store(s, old)
          {:ok, s}

        true ->
          change(s, old, packet)
          {:ok, %{s | published: now()}}
      end
    end
  end

  defp change(s, old, packet) do
    delta = s.module.diff(old, packet)
    :ets.insert(s.table, {{:delta, packet.version}, delta})
    store(s, packet)
    trim(s.table)
    s.module.publish(s.scope, s.key, {:cell_delta, delta})
  end

  defp store(s, packet) do
    :ets.insert(s.table, [{:snapshot, packet}, {:compact, s.module.compact(packet)}])
    :ets.delete(s.table, :last)
  end

  defp trim(table) do
    versions = :ets.select(table, [{{{:delta, :"$1"}, :_}, [], [:"$1"]}])

    for version <- Enum.drop(versions, -@history), do: :ets.delete(table, {:delta, version})
  end

  defp now, do: System.monotonic_time(:millisecond)
end
