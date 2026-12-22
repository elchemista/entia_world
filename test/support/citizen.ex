defmodule Playground.Citizen do
  @moduledoc false
  use EntiaWorld.Actor,
    type: :citizen,
    record: [schema: Playground.CitizenRecord, prefix: "citizen:"]

  runtime(:on_demand, idle_timeout: 60)
  field :gold, :integer, default: 0, min: 0
  field :x, :number, default: 0.0
  field :y, :number, default: 0.0
  command :earn
  command :walk

  @impl true
  def handle_create(%{gift: gold}, ctx), do: set(ctx, :gold, gold)
  def handle_create(_, ctx), do: ctx

  @impl true
  def handle_command(:earn, %{gold: gold}, ctx), do: set(ctx, :gold, ctx.state.gold + gold)
  def handle_command(:walk, %{x: x}, ctx), do: set(ctx, :x, x)
end
