defmodule Ironvale.Forge do
  @moduledoc "Spends an ingot and queues delivery of a sword in the same commit."
  use EntiaWorld.Actor, type: :forge

  field :x, :integer, required: true
  field :y, :integer, required: true
  field :iron, :integer, default: 1, min: 0
  command :craft, params: [player_id: :id]

  @impl true
  def handle_command(:craft, _, %{state: %{iron: 0}}), do: {:error, :out_of_iron}

  def handle_command(:craft, %{player_id: id}, ctx) do
    ctx
    |> set(:iron, ctx.state.iron - 1)
    |> deliver({:player, id}, :sword_ready, %{item: "Dawnblade"}, after: 2_000)
  end
end
