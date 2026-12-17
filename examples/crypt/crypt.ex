defmodule Crypt do
  use EntiaWorld.World
  space :cartesian, cell_size: 16
  actor Crypt.Knight
  actor Crypt.Skeleton
  actor Crypt.Shrine
end
