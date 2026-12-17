defmodule Playground.Courier do
  @moduledoc false
  use EntiaWorld.Actor, type: :empire
  ability Examples.Position
  ability Realm.Treasury
  ability Playground.Bonus
  law Playground.Audit
  trait :mobile

  command :move, params: [x: :integer]
  @impl true
  def handle_command(:move, %{x: x}, ctx), do: ctx |> set(:x, x) |> apply_effects()
end
