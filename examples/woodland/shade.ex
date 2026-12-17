defmodule Woodland.Shade do
  @moduledoc "A grove slows rangers under its canopy."
  use EntiaWorld.Effect
  targets [:ranger]
  modifier :speed, :multiply, 0.5
end
