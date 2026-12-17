defmodule Realm.GoldLimit do
  @moduledoc "Caps the treasury balance before the proposed change is validated."
  use EntiaWorld.Law, requires: [:gold]

  @impl true
  def apply(ctx, opts), do: set(ctx, :gold, min(ctx.state.gold, opts[:max]))
end
