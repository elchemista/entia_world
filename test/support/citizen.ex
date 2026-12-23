defmodule Playground.Citizen do
  @moduledoc false
  use EntiaWorld.Actor,
    type: :citizen,
    record: [
      schema: Playground.CitizenRecord,
      prefix: "citizen:",
      aliases: [home: :city, motto: :note],
      movable: [:home]
    ]

  runtime(:on_demand, idle_timeout: 60)
  field :gold, :integer, default: 0, min: 0
  field :x, :number, default: 0.0
  field :y, :number, default: 0.0
  field :home, :string
  field :motto, :string
  command :earn
  command :move
  command :boast
  command :walk

  @impl true
  def handle_create(%{gift: gold}, ctx), do: set(ctx, :gold, gold)
  def handle_create(_, ctx), do: ctx

  @impl true
  def handle_command(:earn, %{gold: gold}, ctx), do: set(ctx, :gold, ctx.state.gold + gold)
  def handle_command(:walk, %{x: x}, ctx), do: set(ctx, :x, x)
  def handle_command(:move, %{to: city}, ctx), do: set(ctx, :home, city)
  def handle_command(:boast, %{motto: motto}, ctx), do: set(ctx, :motto, motto)
end
