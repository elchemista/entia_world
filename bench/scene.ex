defmodule Bench.Scene do
  use EntiaWorld.World
  space :cartesian, cell_size: 8
  actor Bench.Agent
end
