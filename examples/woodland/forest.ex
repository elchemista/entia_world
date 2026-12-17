defmodule Woodland.Forest do
  @moduledoc "One deterministic grove per requested cell."
  use EntiaWorld.Placement, key: "forest"

  @impl true
  def place({x, y}, ctx) do
    radius = 2 + :erlang.phash2({ctx.seed, x, y}, 2)
    [{"grove", Woodland.Grove, x: x * ctx.cell_size + 2, y: y * ctx.cell_size, radius: radius}]
  end
end
