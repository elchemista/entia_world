defmodule Crypt do
  @moduledoc "A dungeon where a nearby shrine changes the outcome of a duel."
  use EntiaWorld.World
  space :cartesian, cell_size: 16
  actor Crypt.Knight
  actor Crypt.Skeleton
  actor Crypt.Shrine
end
