defmodule EntiaWorld.Mission do
  @moduledoc """
  One active mission per actor. Use `phase/3` to save progress and optionally
  schedule a wake-up. Call `complete/1` to finish. Each scheduled wake-up
  belongs to a specific phase revision and becomes obsolete when it changes.
  """
  alias EntiaWorld.Transition
  @callback start(map(), Transition.t()) :: Transition.result()
  @callback handle_event(atom(), map(), Transition.t()) :: Transition.result()
end
