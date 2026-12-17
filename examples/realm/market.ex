defmodule Realm.Market do
  @moduledoc "A passive market whose reach sets the radius of its effect."
  use EntiaWorld.Actor, type: :market
  runtime :passive
  ability Examples.Position
  trait :tradable

  field :reach, :integer, min: 0, max: 20, default: 5
  emits Realm.Prosperity, radius: :reach
end
