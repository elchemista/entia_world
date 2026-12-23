defmodule EntiaWorld.Passage do
  @moduledoc """
  When something that moves is inside a circle, worked out before it happens. A
  route is a list of straight legs, each with its two instants. Whoever watches
  the circle schedules the entry and the exit and does nothing in between.

      route = Passage.legs(leaves, arrives, turns, fn at -> position(at) end)
      [{enters, exits}] = Passage.windows(route, {x, y}, 12)

  Everything is computed from its arguments: no process, no storage.
  """
  alias EntiaWorld.Spatial

  @type leg :: %{
          from: DateTime.t(),
          until: DateTime.t(),
          start: Spatial.point(),
          finish: Spatial.point()
        }
  @typedoc "A radius, or what it is during one leg. `nil` hides the traveller for that leg."
  @type radius :: number() | (leg() -> number() | nil)

  @doc """
  The legs between two instants, cut at every turn that falls between them. Cut a
  leg again wherever something about the traveller changes. Empty when the time
  is over before it starts.
  """
  @spec legs(DateTime.t(), DateTime.t(), [DateTime.t()], (DateTime.t() -> Spatial.point())) ::
          [leg()]
  def legs(from, until, turns, position) do
    if DateTime.before?(from, until) do
      turns
      |> Enum.filter(&(DateTime.after?(&1, from) and DateTime.before?(&1, until)))
      |> Enum.concat([from, until])
      |> Enum.sort(DateTime)
      |> Enum.dedup()
      |> Enum.map(&{&1, position.(&1)})
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [{first, start}, {last, finish}] ->
        %{from: first, until: last, start: start, finish: finish}
      end)
    else
      []
    end
  end

  @doc "Times spent inside the circle, in order. Legs that touch make one window."
  @spec windows([leg()], Spatial.point(), radius()) :: [{DateTime.t(), DateTime.t()}]
  def windows(legs, center, radius) do
    legs
    |> Enum.flat_map(&List.wrap(window(&1, center, reach(radius, &1))))
    |> Enum.reduce([], &join/2)
    |> Enum.reverse()
  end

  @doc "Whether the route touches the circle at all: cheap enough to ask first."
  @spec crosses?([leg()], Spatial.point(), number()) :: boolean()
  def crosses?(legs, center, radius),
    do: Enum.any?(legs, &(chord(&1.start, &1.finish, center, radius) != nil))

  @doc "The part of a segment inside a circle, as fractions of its length."
  @spec chord(Spatial.point(), Spatial.point(), Spatial.point(), number()) ::
          {float(), float()} | nil
  def chord({x, y}, {to_x, to_y}, {center_x, center_y}, radius) do
    {dx, dy} = {to_x - x, to_y - y}
    {ox, oy} = {x - center_x, y - center_y}
    a = dx * dx + dy * dy
    b = 2 * (ox * dx + oy * dy)
    c = ox * ox + oy * oy - radius * radius
    clip(a, b, c)
  end

  # Standing still: inside for the whole time or never.
  defp clip(a, _, c) when a == 0, do: if(c <= 0, do: {0.0, 1.0})

  defp clip(a, b, c) do
    discriminant = b * b - 4 * a * c

    if discriminant >= 0 do
      root = :math.sqrt(discriminant)
      low = max(0.0, (-b - root) / (2 * a))
      high = min(1.0, (-b + root) / (2 * a))
      if high > low, do: {low, high}
    end
  end

  defp reach(radius, leg) when is_function(radius, 1), do: radius.(leg)
  defp reach(radius, _), do: radius

  defp window(_, _, nil), do: nil

  defp window(%{from: from, until: until} = leg, center, radius) do
    with {low, high} <- chord(leg.start, leg.finish, center, radius) do
      length = DateTime.diff(until, from, :microsecond)
      {at(from, length * low), at(from, length * high)}
    end
  end

  defp at(from, elapsed), do: DateTime.add(from, round(elapsed), :microsecond)

  defp join({same, same}, windows), do: windows

  defp join({enters, exits} = window, [{start, edge} | rest] = windows) do
    if DateTime.compare(edge, enters) == :eq,
      do: [{start, exits} | rest],
      else: [window | windows]
  end

  defp join(window, []), do: [window]
end
