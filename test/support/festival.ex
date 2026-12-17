defmodule Playground.Festival do
  use EntiaWorld.Effect
  targets [:empire]
  priority -1
  modifier :gold, :multiply, 2
end
