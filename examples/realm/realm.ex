defmodule Realm do
  @moduledoc "A trading world with an optional training ruleset."
  use EntiaWorld.World
  space :cartesian, cell_size: 16
  extension Realm.Trade
  ruleset :training, allow: [:empire], laws: [{Realm.GoldLimit, max: 10}]
end
