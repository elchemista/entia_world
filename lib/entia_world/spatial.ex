defmodule EntiaWorld.Spatial do
  @moduledoc """
  In-memory index of circular envelopes over the world grid. An envelope
  encloses everything one entry can reach, such as a tower with the ground it guards.
  The index answers which entries may be visible in a cell. The application
  evaluates exact positions when it observes them.

  One process owns the index and changes one entry at a time. Any process can
  read it. Small envelopes are listed under each cell they cover. Wide ones are
  compared with a cell only when somebody asks for it. Nothing is persisted:
  the index is derived from committed state and rebuilt with its owner.
  """
  alias EntiaDB, as: DB

  @enforce_keys [:table, :size]
  defstruct [:table, :size]

  @type t :: %__MODULE__{table: :ets.tid(), size: number()}
  @type point :: {number(), number()}
  @type box :: {number(), number(), number(), number()}
  @typedoc "The cells covered by an entry, or its bounds when it covers too many."
  @type area :: {:cells, [String.t()]} | {:box, box()}

  # Listing an envelope wider than this many cells costs more than comparing it.
  @wide 3

  @spec new(number()) :: t()
  def new(size) when is_number(size) and size > 0 do
    table = :ets.new(__MODULE__, [:ordered_set, :protected, read_concurrency: true])
    %__MODULE__{table: table, size: size}
  end

  @doc "Insert or move one entry. Returns the areas to refresh, empty if nothing changed."
  @spec put(t(), DB.key(), point(), number()) :: [area()]
  def put(%{table: table} = index, id, {x, y} = point, radius) when radius >= 0 do
    case :ets.lookup(table, {:entry, id}) do
      [{_, ^point, ^radius, _}] ->
        []

      previous ->
        area = area(index, x, y, radius)
        # New rows first: a concurrent reader never misses an entry that moves.
        :ets.insert(table, [{{:entry, id}, point, radius, area} | rows(area, id)])
        Enum.uniq(for({_, _, _, old} <- previous, do: leave(table, id, old, area)) ++ [area])
    end
  end

  defp leave(table, id, old, area) do
    Enum.each(keys(old, id) -- keys(area, id), &:ets.delete(table, &1))
    old
  end

  @doc "Forget one entry. Returns the area it covered."
  @spec delete(t(), DB.key()) :: [area()]
  def delete(%{table: table}, id) do
    case :ets.take(table, {:entry, id}) do
      [{_, _, _, area}] ->
        Enum.each(keys(area, id), &:ets.delete(table, &1))
        [area]

      [] ->
        []
    end
  end

  @doc "Entries that may be visible in a cell, including neighbours reaching into it."
  @spec candidates(t(), String.t()) :: [DB.key()]
  def candidates(%{table: table} = index, key) do
    near = :ets.select(table, [{{{:cell, key, :"$1"}}, [], [:"$1"]}])
    cell = bounds(index, key)

    wide =
      for [id, box] <- :ets.match(table, {{:wide, :"$1"}, :"$2"}), overlaps?(cell, box), do: id

    near ++ wide
  end

  @doc "The area an entry covers, or `nil`."
  @spec area(t(), DB.key()) :: area() | nil
  def area(%{table: table}, id), do: :ets.lookup_element(table, {:entry, id}, 4, nil)

  @doc "Which of the given cells touch at least one area."
  @spec touching(t(), [area()], Enumerable.t()) :: [String.t()]
  def touching(_, [], _), do: []

  def touching(index, areas, cells) do
    {listed, boxes} = Enum.split_with(areas, &match?({:cells, _}, &1))
    listed = for {_, keys} <- listed, key <- keys, into: MapSet.new(), do: key

    Enum.filter(cells, fn key ->
      MapSet.member?(listed, key) or
        (boxes != [] and within?(bounds(index, key), boxes))
    end)
  end

  defp within?(cell, boxes), do: Enum.any?(boxes, fn {_, box} -> overlaps?(cell, box) end)

  defp area(%{size: size}, x, y, r) do
    if r > size * @wide,
      do: {:box, {x - r, y - r, x + r, y + r}},
      else: {:cells, Enum.uniq([DB.spatial_cell(x, y, size) | DB.spatial_cells(x, y, r, size)])}
  end

  defp rows({:box, box}, id), do: [{{:wide, id}, box}]
  defp rows(area, id), do: for(key <- keys(area, id), do: {key})

  defp keys({:box, _}, id), do: [{:wide, id}]
  defp keys({:cells, cells}, id), do: for(cell <- cells, do: {:cell, cell, id})

  defp bounds(%{size: size}, key) do
    [x, y] = key |> String.split(":") |> Enum.map(&String.to_integer/1)
    {x * size, y * size, (x + 1) * size, (y + 1) * size}
  end

  defp overlaps?({a, b, c, d}, {x, y, u, v}), do: a <= u and c >= x and b <= v and d >= y
end
