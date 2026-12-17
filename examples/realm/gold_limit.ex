defmodule Realm.GoldLimit do
  use EntiaWorld.Law, requires: [:gold]

  @impl true
  def apply(ctx, opts), do: set(ctx, :gold, min(ctx.state.gold, opts[:max]))
end
