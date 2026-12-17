defmodule Playground.Festivals do
  use EntiaWorld.Extension
  actor Playground.Fair
  actor Realm.Market
  actor Playground.Courier
  ruleset :audit, allow: [:empire], laws: [{Realm.GoldLimit, max: 9}]
end
