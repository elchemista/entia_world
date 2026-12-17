defmodule EntiaWorld.Sensor do
  @moduledoc """
  A world policy that caps a viewer's requested radius. All enabled caps apply
  to both observations and targeted interactions. Read authoritative viewer state.
  """
  @callback radius(EntiaWorld.Actor.t()) :: number()
end
