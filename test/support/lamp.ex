defmodule Playground.Lamp do
  @moduledoc false
  use EntiaWorld.Actor, type: :lamp
  runtime(:passive)
  field :x, :number, default: 0
  field :y, :number, default: 0
end
