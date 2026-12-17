defmodule Woodland.Boots do
  @moduledoc "Boots increase speed while equipped."
  use EntiaWorld.Item, key: :boots
  slot :feet
  modifier :speed, :add, 4
  sprite "boots.webp"
end
