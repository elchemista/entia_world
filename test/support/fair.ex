defmodule Playground.Fair do
  @moduledoc false
  use EntiaWorld.Actor, type: :fair
  ability Examples.Position
  runtime :passive
  emits Playground.Festival, radius: 5
end
