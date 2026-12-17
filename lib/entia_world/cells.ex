defmodule EntiaWorld.Cells do
  @moduledoc false
  alias EntiaDB, as: DB

  # This directory only holds handles. EntiaDB owns the spatial index and
  # the compressed, paged projection for each nonempty cell in use.
  def init(world, opts) do
    fields = Keyword.get(opts, :projection, [:x, :y])
    limit = Keyword.get(opts, :cache_cells, 32)
    idle = Keyword.get(opts, :cache_idle, 30_000)

    cond do
      is_nil(fields) or is_nil(world.selector.cell_size) ->
        {:ok, world}

      not (is_list(fields) and is_integer(limit) and limit > 0 and is_integer(idle) and idle > 0) ->
        {:error, :invalid_projection}

      true ->
        table = :ets.new(__MODULE__, [:set, :public, read_concurrency: true])

        {:ok,
         %{
           world
           | projection: Enum.uniq([:x, :y | fields]),
             cells: %{table: table, limit: limit, idle: idle}
         }}
    end
  end

  def get(world, cell) do
    case lookup(world.cells, cell) do
      nil -> GenServer.call(world.owner, {:cell, cell}, :infinity)
      view -> view
    end
  end

  defp lookup(%{table: table, idle: idle}, cell) do
    case :ets.lookup(table, cell) do
      [{_, view, last}] ->
        now = now()
        if now - last >= min(100, div(idle, 4)), do: :ets.update_element(table, cell, {3, now})
        if :ets.info(view.table, :size) != :undefined, do: view

      [] ->
        nil
    end
  end

  # Only the world owner opens or retires views. Concurrent misses converge
  # here, while hits and reads do not enter the owner's mailbox.
  def open(world, cell) do
    lookup(world.cells, cell) || start(world, cell)
  end

  defp start(%{cells: cells} = world, cell) do
    table = cells.table
    size = :ets.info(table, :size)

    if size >= cells.limit do
      oldest = Enum.min_by(:ets.tab2list(table), &elem(&1, 2))
      drop(table, oldest)
    end

    case DB.cache(world.db, cell, fields: world.projection, compressed: true, async: true) do
      {:ok, view} ->
        true = :ets.insert(table, {cell, view, now()})
        if size == 0, do: Process.send_after(self(), :expire_cells, cells.idle)
        view

      {:error, _} ->
        nil
    end
  end

  def expire(%{table: table, idle: idle}) do
    before = now() - idle
    for {_, _, last} = entry <- :ets.tab2list(table), last <= before, do: drop(table, entry)
    if :ets.info(table, :size) > 0, do: Process.send_after(self(), :expire_cells, idle)
  end

  defp drop(table, {cell, view, _}) do
    :ets.delete(table, cell)
    DB.unsubscribe(view)
  end

  def list(%{cells: nil}), do: []
  def list(world), do: :ets.tab2list(world.cells.table)

  defp now, do: System.monotonic_time(:millisecond)
end
