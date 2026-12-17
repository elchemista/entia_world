defmodule Woodland.Gather do
  @moduledoc "A contextual mission that produces one tonic after collecting herbs."
  use EntiaWorld.Mission
  target_traits [:harvestable]
  requires [:forager]
  range 3

  presentation do
    label "Gather herbs"
    icon "leaf"
  end

  @impl true
  def start(_, ctx), do: phase(ctx, :mix, after: 100)

  @impl true
  def handle_event(:mix, _, ctx), do: ctx |> EntiaWorld.Inventory.give(:tonic) |> complete()
end
