defmodule Ironvale.Player do
  use EntiaWorld.Actor, type: :player

  field :x, :integer, required: true
  field :y, :integer, required: true
  field :inventory, :list, default: [], public: false

  @impl true
  def handle_message(:sword_ready, %{item: sword}, %{from: {:forge, _}} = ctx) do
    set(ctx, :inventory, [sword | ctx.state.inventory])
  end
end
