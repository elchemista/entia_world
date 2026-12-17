defmodule Ironvale.Player do
  @moduledoc "Accepts deliveries from the forge into a private inventory."
  use EntiaWorld.Actor, type: :player

  field :x, :integer, required: true
  field :y, :integer, required: true
  field :inventory, :list, default: [], public: false

  @impl true
  def handle_message(:sword_ready, %{item: sword}, %{from: {:forge, _}} = ctx) do
    set(ctx, :inventory, [sword | ctx.state.inventory])
  end
end
