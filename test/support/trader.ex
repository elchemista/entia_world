defmodule Playground.Trader do
  @moduledoc false
  use EntiaWorld.Actor,
    type: :trader,
    record: [schema: Playground.CitizenRecord, prefix: "trader:"]

  runtime :on_demand, idle_timeout: 60
  field :gold, :integer, default: 0, min: 0
  on :welcomed, run: :earn, at: :trader

  @impl true
  def authorize(_, :owner, _), do: :ok
  def authorize(_, _, _), do: {:error, :forbidden}

  action earn(params, ctx), do: set(ctx, :gold, ctx.state.gold + Map.get(params, :gold, 1))
end
