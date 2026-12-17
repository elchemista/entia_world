defmodule Bench.Scene do
  @moduledoc "Benchmark world for measuring the cost of movement and local observations."
  use EntiaWorld.World
  space :cartesian, cell_size: 8
  actor Bench.Agent
end
