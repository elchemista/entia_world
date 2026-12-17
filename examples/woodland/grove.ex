defmodule Woodland.Grove do
  @moduledoc "A passive region where rangers can gather herbs."
  use EntiaWorld.Zone, type: :grove, max_radius: 10
  trait :harvestable
  emits Woodland.Shade, radius: :radius
  model "grove.glb"
end
