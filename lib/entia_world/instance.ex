defmodule EntiaWorld.Instance do
  @moduledoc false
  use GenServer, restart: :temporary, shutdown: :infinity
  alias EntiaDB, as: DB
  alias EntiaWorld.{Cells, Runtime, Store, World}

  def start_link({module, path, id, _} = args) do
    key = {module, path, id}

    with {:ok, pid} <-
           GenServer.start_link(__MODULE__, args,
             name: {:via, Registry, {EntiaWorld.Registry, key}}
           ) do
      {:ok, pid, GenServer.call(pid, :world)}
    end
  end

  @impl true
  def init({module, path, id, opts}) do
    Process.flag(:trap_exit, true)
    namespace = :crypto.hash(:sha256, :erlang.term_to_binary({module, id})) |> Base.encode16()
    workers = opts[:workers] || min(4, System.schedulers_online())

    with :ok <- File.mkdir_p(Path.dirname(path)),
         {:ok, db} <- DB.open(path, namespace: namespace, wal: true, runtime: [workers: workers]) do
      with {:ok, world} <- Store.configure(db, module, id, opts),
           {:ok, ready} <- Cells.init(world, opts) do
        start_runtime(ready)
      else
        {:error, reason} ->
          DB.close(db)
          {:stop, reason}
      end
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  defp start_runtime(world) do
    {:ok, sup} =
      DynamicSupervisor.start_link(
        strategy: :one_for_one,
        max_restarts: 1_000,
        max_seconds: 5
      )

    world = %{world | supervisor: sup, owner: self()}

    for {type, module} <- World.definition(world).actors do
      if module.__actor__().mode == :resident, do: start_residents(world, type, module)
      if listen?(module), do: {:ok, _} = Runtime.listen(world, type)
    end

    {:ok, world}
  end

  # A resident whose record vanished before restart is missing from the
  # initial scan. Its mailbox can still have an earlier event to acknowledge.
  defp listen?(module),
    do: module.__actor__().mode == :on_demand or Runtime.record_listener?(module)

  defp start_residents(world, type, module) do
    case EntiaWorld.Record.binding_for(module) do
      nil ->
        {:ok, objects} = DB.members(world.db, DB.World.of_type(world.selector, type))
        for {:object, _, id} <- objects, do: {:ok, _} = Runtime.activate(world, {type, id})

      binding ->
        {:ok, actors} = EntiaWorld.Record.find(world, type, binding, binding[:where] || [], :all)
        for actor <- actors, do: {:ok, _} = Runtime.activate(world, {type, actor.id})
    end
  end

  @impl true
  def handle_call(:world, _, world), do: {:reply, world, world}

  def handle_call({:cell, cell}, _, world), do: {:reply, Cells.open(world, cell), world}

  @impl true
  def handle_info({:retire, pid}, world) do
    DynamicSupervisor.terminate_child(world.supervisor, pid)
    {:noreply, world}
  end

  def handle_info(:expire_cells, world) do
    Cells.expire(world.cells)
    {:noreply, world}
  end

  def handle_info({:EXIT, sup, reason}, %{supervisor: sup} = world), do: {:stop, reason, world}

  @impl true
  def terminate(_, world) do
    for {type, module} <- World.definition(world).actors, listen?(module) do
      DB.off_ready(world.db, type)
    end

    if Process.info(world.supervisor), do: Supervisor.stop(world.supervisor)
    DB.close(world.db)
  end
end
