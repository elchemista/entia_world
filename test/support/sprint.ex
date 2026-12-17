defmodule Playground.Sprint do
  @moduledoc false
  use EntiaWorld.Item, key: :sprint
  duration 800
  modifier :speed, :multiply, 2
end
