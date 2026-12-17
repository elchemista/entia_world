defmodule Playground.Fair do
  use EntiaWorld.Actor, type: :fair
  ability Examples.Position
  runtime :passive
  emits Playground.Festival, radius: 5
end
