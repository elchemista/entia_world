defmodule Woodland.Tonic do
  @moduledoc "A timed bonus that refreshes on use."
  use EntiaWorld.Item, key: :tonic
  duration seconds(60)
  modifier :speed, :multiply, 1.5
  sprite "tonic.webp"
end
