defmodule Ironvale.Realm do
  @moduledoc "A world where players compete for a limited supply of iron."
  use EntiaWorld.World
  space :cartesian, cell_size: 16
  actor Ironvale.Player
  actor Ironvale.Forge
end
