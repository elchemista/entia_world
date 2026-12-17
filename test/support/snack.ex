defmodule Playground.Snack do
  @moduledoc false
  use EntiaWorld.Item, key: :snack
  modifier :speed, :add, 1
end
