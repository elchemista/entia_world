defmodule Playground.Hold do
  @moduledoc false
  use EntiaWorld.Ability, requires: [:fuel]
  field :crates, :integer, default: 0, min: 0, max: 5
  action load(%{crates: n}, ctx), do: set(ctx, :crates, ctx.state.crates + n)
end
