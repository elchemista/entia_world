defmodule Woodland do
  @moduledoc "A small exploring and gathering game."
  use EntiaWorld.World
  space :cartesian, cell_size: 16
  extension Woodland.Adventure
end
