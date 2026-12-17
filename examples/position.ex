defmodule Examples.Position do
  @moduledoc "Adds Cartesian coordinates with a default position at the origin."
  use EntiaWorld.Ability

  field :x, :number, default: 0
  field :y, :number, default: 0
end
