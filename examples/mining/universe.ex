defmodule Mining.Universe do
  @moduledoc "A shared mining world with a cargo limit for every fleet."
  use EntiaWorld.World, version: 1
  space :cartesian, dimensions: 2, cell_size: 32
  actor Mining.Asteroid
  actor Mining.Fleet
  law Mining.Capacity
end
