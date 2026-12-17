defmodule Playground.Woods do
  @moduledoc false
  use EntiaWorld.World
  space :cartesian, cell_size: 16
  extension Woodland.Adventure
  item Playground.Sprint
  item Playground.Snack
  subscriber Playground.WoodlandLog
  entry :recipe, "bread", Playground.Snack, order: 10
  ruleset :town, allow: [:ranger]
end
