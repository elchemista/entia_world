defmodule Playground.RecordWorld do
  @moduledoc false
  use EntiaWorld.World
  space(:cartesian, cell_size: 10)
  actor Playground.Citizen
  actor Playground.Lamp
end
