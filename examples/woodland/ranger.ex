defmodule Woodland.Ranger do
  @moduledoc "A player whose equipment, consumables and location change effective speed."
  use EntiaWorld.Actor, type: :ranger
  ability Examples.Position
  ability EntiaWorld.Inventory
  trait :forager

  metric :speed, default: 10, max: 40
  field :sight, :integer, min: 0, default: 6
  reacts_to Woodland.Shade
  mission :gather, Woodland.Gather

  presentation do
    label "Ranger"
    icon "bow"
    color "#298457"
  end

  visual do
    sprite "ranger.webp"
    anchor 0.5, 1
    animation :idle, "idle"
    sound :step, "step.ogg"
  end

  variant :scout do
    defaults speed: 12, inventory: %{boots: 1, tonic: 2}
    sprite "scout.webp"
    animation :moving, "run"
  end

  command :walk, params: [x: :integer]
  command :inspect, target_traits: [:zone], range: 4, label: "Inspect"
  command :restore_sight

  @impl true
  def authorize(:restore_sight, :recovery, _), do: :ok
  def authorize(:restore_sight, _, _), do: {:error, :denied}
  def authorize(_, _, _), do: :ok

  @impl true
  def handle_command(:walk, %{x: x}, ctx) do
    ctx
    |> set(:x, x)
    |> capture([:variant, :x, :y])
    |> emit(:walked, id: ctx.id, x: x)
  end

  def handle_command(:inspect, _, ctx), do: reply(ctx, ctx.target.state.radius)
  def handle_command(:restore_sight, _, %{state: %{sight: 0}} = ctx), do: set(ctx, :sight, 6)
  def handle_command(:restore_sight, _, ctx), do: ctx
end
