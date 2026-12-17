defmodule Realm do
  use EntiaWorld.World
  space :cartesian, cell_size: 16
  extension Realm.Trade
  ruleset :training, allow: [:empire], laws: [{Realm.GoldLimit, max: 10}]
end
