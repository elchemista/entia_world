defmodule Playground.Resident do
  use EntiaWorld.Actor, type: :resident
  runtime :resident, idle_timeout: 10
  has_many :counter
  field :ticks, :integer, default: 0
  @impl true
  def handle_event(:tick, _, ctx), do: set(ctx, :ticks, ctx.state.ticks + 1)
end
