defmodule EntiaWorld.Spatial do
  @moduledoc """
  Spatial projection for objects with moving parts. Each root has one EntiaDB
  point and a conservative radius enclosing its trajectory. The exact position
  and visibility are evaluated by the application at observation time.

  A single publisher owns each projection type in a world. Store the returned
  rows in the same ETS generation as the application's geometry. Small envelopes
  are indexed by cell, oversized ones are intersected lazily against active cells.
  """
  alias EntiaDB, as: DB
  alias EntiaDB.World, as: Grid
  alias EntiaWorld.World

  @type point :: {number(), number()}
  @type points :: %{optional(EntiaDB.key()) => point()}

  @doc "Build an immutable generation of the envelope index without writing to the world."
  @spec build(World.t(), atom(), Enumerable.t()) :: {points(), list()}
  def build(%{selector: grid} = world, type, roots) do
    size = grid.cell_size

    {points, edges, wide, reverse} =
      Enum.reduce(roots, {%{}, %{}, %{}, []}, fn
        {id, {x, y} = pos, r}, {points, edges, wide, reverse} when is_number(r) and r >= 0 ->
          points = Map.put(points, id, pos)

          if r > size * 3 do
            bounds = {x - r, y - r, x + r, y + r}
            {points, edges, Map.put(wide, id, bounds), reverse}
          else
            center = DB.spatial_cell(x, y, size)
            cells = DB.spatial_cells(x, y, r, size)

            edges = add_edges(edges, List.delete(cells, center), id)
            {points, edges, wide, [{{__MODULE__, id}, cells} | reverse]}
          end
      end)

    extra = for {key, ids} <- edges, do: {{__MODULE__, :edge, key}, ids}
    {points, [{__MODULE__, {world.db, grid, type, wide}} | reverse] ++ extra}
  end

  defp add_edges(edges, cells, id),
    do: Enum.reduce(cells, edges, fn key, acc -> Map.update(acc, key, [id], &[id | &1]) end)

  @doc "Update only moved or removed centers. A cold start reconciles orphaned points."
  @spec replace(World.t(), atom(), points() | nil, points()) :: :ok | {:error, term()}
  def replace(%{db: db, selector: grid} = world, type, nil, points) do
    with {:ok, members} <- DB.members(db, Grid.of_type(grid, type)) do
      previous = Map.new(members, fn {:object, _, id} -> {id, :old} end)
      replace(world, type, previous, points)
    end
  end

  def replace(%{db: db, selector: grid}, type, previous, points) do
    puts =
      for {id, {x, y} = pos} <- points, previous[id] != pos do
        {:put, DB.object(type, id),
         %{grid.by => grid.key, grid.x => x, grid.y => y, "ew_version" => 1}}
      end

    deletes =
      for id <- Map.keys(previous), not is_map_key(points, id), do: {:delete, DB.object(type, id)}

    case puts ++ deletes do
      [] -> :ok
      ops -> with {:ok, _} <- DB.write(db, ops), do: :ok
    end
  end

  @doc "Candidate root IDs for one cell, including neighboring trajectories."
  @spec candidates(:ets.tid(), String.t()) :: [EntiaDB.key()]
  def candidates(table, key) do
    {db, grid, type, wide} = :ets.lookup_element(table, __MODULE__, 2)
    {x, y, _, _} = area = bounds(grid, key)
    cell = Grid.cell(grid, x, y)
    {:ok, members} = DB.members(db, Grid.of_type(cell, type))
    roots = for {:object, _, id} <- members, do: id
    edges = :ets.lookup_element(table, {__MODULE__, :edge, key}, 2, [])
    large = for {id, box} <- wide, overlaps?(area, box), do: id
    Enum.uniq(roots ++ edges ++ large)
  end

  @doc "Resolve oversized trajectories only against cells currently being watched."
  @spec interests(:ets.tid(), EntiaDB.key(), (-> Enumerable.t())) :: [String.t()]
  def interests(table, id, active) do
    case :ets.lookup_element(table, {__MODULE__, id}, 2, nil) do
      nil ->
        {_, grid, _, wide} = :ets.lookup_element(table, __MODULE__, 2)

        if box = wide[id], do: touching(active.(), grid, box), else: []

      cells ->
        cells
    end
  end

  defp touching(keys, grid, box),
    do: Enum.filter(keys, &overlaps?(bounds(grid, &1), box))

  defp bounds(%{cell_size: size}, key) do
    [x, y] = String.split(key, ":") |> Enum.map(&String.to_integer/1)
    {x * size, y * size, (x + 1) * size, (y + 1) * size}
  end

  defp overlaps?({a, b, c, d}, {x, y, u, v}), do: a <= u and c >= x and b <= v and d >= y
end
