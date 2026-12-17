defmodule Realm.Market do
  use EntiaWorld.Actor, type: :market
  runtime :passive
  ability Examples.Position
  trait :tradable

  field :reach, :integer, min: 0, max: 20, default: 5
  emits Realm.Prosperity, radius: :reach
end
