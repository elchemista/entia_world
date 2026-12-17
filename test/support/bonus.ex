defmodule Playground.Bonus do
  @moduledoc false
  use EntiaWorld.Ability, traits: [:trader]
  reacts_to Playground.Festival, with: :double
  @behaviour EntiaWorld.Mission
  mission :festival, __MODULE__

  @impl true
  def start(_, ctx), do: phase(ctx, :visit, after: 0)

  @impl true
  def handle_event(:visit, _, ctx), do: ctx |> set(:gold, ctx.state.gold + 1) |> complete()

  def double(effect, ctx) do
    set(ctx, :gold, EntiaWorld.Effect.modify([effect], :gold, ctx.state.gold))
  end
end
