defmodule Playground.OpenScene do
  use EntiaWorld.World
  space :cartesian, cell_size: 10
  actor Playground.Counter
  actor Playground.Resident
  actor Playground.Beacon
end
