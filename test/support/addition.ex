defmodule Playground.Addition do
  @moduledoc false
  use EntiaWorld.Ability, requires: [:value]

  field :steps, :integer, default: 0
  command :add, with: :add, params: [amount: :integer]

  def add(:add, %{amount: amount}, ctx) do
    next = ctx.state.value + amount * ctx.opts[:scale]
    ctx |> set(:value, next) |> set(:steps, ctx.state.steps + 1) |> reply(next)
  end
end
