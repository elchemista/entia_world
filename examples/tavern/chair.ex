defmodule Tavern.Chair do
  @moduledoc "A chair knows who sits on it because it listens, not because anyone tells it."
  use EntiaWorld.Actor, type: :chair
  runtime :on_demand, idle_timeout: 1_000
  field :table, :string, required: true
  field :taken_by, :string

  # In the commit of the one who sits: a taken chair leaves them standing.
  on :sat_down, run: :occupy, at: :chair, now: true
  on :stood_up, run: :release, at: :chair, now: true

  action occupy(_, %{state: %{taken_by: name}}) when is_binary(name), do: {:error, :chair_taken}
  action occupy(%{source: {_, name}}, ctx), do: set(ctx, :taken_by, name)
  action release(_, ctx), do: set(ctx, :taken_by, nil)
end
