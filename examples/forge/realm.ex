defmodule Ironvale.Realm do
  use EntiaWorld.World
  space :cartesian, cell_size: 16
  actor Ironvale.Player
  actor Ironvale.Forge
end
