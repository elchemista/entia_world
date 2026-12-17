defmodule Woodland.Sight do
  @moduledoc "Caps observations and interactions by the viewer’s sight."
  @behaviour EntiaWorld.Sensor
  @impl true
  def radius(actor), do: Map.get(actor.state, :sight, 0)
end
