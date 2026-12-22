defmodule EntiaWorld.Pyramid do
  @moduledoc """
  Cells of a grid with several sizes, to list paths and areas of any length.

  A shape is listed at the finest level where it covers few cells: a walk
  across a square in small cells, a road across the kingdom in large ones.
  Whoever looks at an area asks each level for the cells over it. The work
  depends on the size of the area, not on how many shapes exist nor on how long
  they are, and no shape has to be compared with everything.

  Cells are `{level, x, y}`, meant as keys of an `EntiaWorld.Directory`. A cell
  finds candidates. The caller decides on the exact geometry. A shape too large
  even for the last level has no cells: list it apart.

  The limits suit most maps. `cells:` changes how many cells a shape is listed in
  (16) or how many a search looks at (256) before it gives up with `:many`. Any
  combination finds the same shapes.

      keys = Pyramid.path([{{0, 0}, {900, 40}}], 32)
      Pyramid.over({100, 0, 120, 10}, 32)
      #=> {:ok, cells}, at least one of them among the keys
  """
  @type point :: {number(), number()}
  @type box :: {left :: number(), bottom :: number(), right :: number(), top :: number()}
  @type cell :: {non_neg_integer(), integer(), integer()}

  # Each level has cells four times wider. The last one takes what is left.
  @factor 4
  @top 7
  # A shape moves to larger cells beyond this many.
  @listed 16
  # An area over more cells than this is not worth looking up cell by cell.
  @looked_up 256

  @doc "Cells crossed by a path of `{from, to}` steps."
  @spec path([{point(), point()}], number(), keyword()) :: [cell()]
  def path(steps, size, opts \\ []) do
    limit = Keyword.get(opts, :cells, @listed)
    finest(&walk(steps, &1, limit), size, 0)
  end

  @doc "Cells touched by a box."
  @spec area(box(), number(), keyword()) :: [cell()]
  def area(box, size, opts \\ []) do
    limit = Keyword.get(opts, :cells, @listed)
    finest(&if(count(box, &1) <= limit, do: cover(box, &1), else: :many), size, 0)
  end

  @doc "Cells of every level that can list something inside a box, or `:many`."
  @spec over(box(), number(), keyword()) :: {:ok, [cell()]} | :many
  def over(box, size, opts \\ []) do
    if count(box, size) > Keyword.get(opts, :cells, @looked_up) do
      :many
    else
      {:ok,
       for(level <- 0..@top, {x, y} <- cover(box, size * @factor ** level), do: {level, x, y})}
    end
  end

  @doc "Cells of every level that can list something along a path, or `:many`."
  @spec along([{point(), point()}], number(), keyword()) :: {:ok, [cell()]} | :many
  def along(steps, size, opts \\ []) do
    limit = Keyword.get(opts, :cells, @looked_up)

    case walk(steps, size, limit) do
      :many ->
        :many

      _ ->
        # Wider levels cross fewer cells.
        {:ok,
         for level <- 0..@top, {x, y} <- walk(steps, size * @factor ** level, limit) do
           {level, x, y}
         end}
    end
  end

  defp finest(cells, size, level) do
    case cells.(size) do
      :many when level < @top -> finest(cells, size * @factor, level + 1)
      :many -> []
      listed -> for {x, y} <- listed, do: {level, x, y}
    end
  end

  # A long step is cut in pieces no longer than a cell, so a diagonal does not
  # list the square around it. Stop as soon as there are too many.
  defp walk(steps, size, limit), do: walk(steps, size, limit, MapSet.new())

  defp walk([], _, _, cells), do: cells

  defp walk([{{x, y}, {u, v}} = step | steps], size, limit, cells) do
    pieces = max(1, ceil(max(abs(u - x), abs(v - y)) / size))

    cells =
      if pieces <= limit, do: Enum.reduce(1..pieces, cells, &piece(&1, &2, step, pieces, size))

    if cells == nil or MapSet.size(cells) > limit,
      do: :many,
      else: walk(steps, size, limit, cells)
  end

  defp piece(n, cells, {{x, y}, {u, v}}, pieces, size) do
    {a, b} = {x + (u - x) * (n - 1) / pieces, y + (v - y) * (n - 1) / pieces}
    {c, d} = {x + (u - x) * n / pieces, y + (v - y) * n / pieces}
    {min(a, c), min(b, d), max(a, c), max(b, d)} |> cover(size) |> Enum.into(cells)
  end

  defp cover({left, bottom, right, top}, size) do
    for x <- floor(left / size)..floor(right / size)//1,
        y <- floor(bottom / size)..floor(top / size)//1,
        do: {x, y}
  end

  defp count({left, bottom, right, top}, size),
    do:
      (floor(right / size) - floor(left / size) + 1) *
        (floor(top / size) - floor(bottom / size) + 1)
end
