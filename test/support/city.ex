defmodule Playground.City do
  @moduledoc false
  use EntiaWorld.World
  space :cartesian, cell_size: 16
  extension Playground.Festivals
end
