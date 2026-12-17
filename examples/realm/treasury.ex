defmodule Realm.Treasury do
  @moduledoc "Collects gold and applies market bonuses at the empire’s position."
  use EntiaWorld.Ability, traits: [:trader], requires: [:x, :y]

  field :gold, :integer, min: 0, default: 0
  command :collect, params: [gold: :integer]
  reacts_to Realm.Prosperity, with: :market_bonus

  def handle_command(:collect, %{gold: amount}, ctx) when amount > 0 do
    ctx |> set(:gold, ctx.state.gold + amount) |> apply_effects()
  end

  def handle_command(:collect, _, _), do: {:error, :invalid_amount}

  def market_bonus(effect, ctx) do
    set(ctx, :gold, EntiaWorld.Effect.modify([effect], :gold, ctx.state.gold))
  end
end
