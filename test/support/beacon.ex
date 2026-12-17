defmodule Playground.Beacon do
  use EntiaWorld.Actor, type: :beacon
  field :x, :integer, required: true
  field :y, :integer, required: true
  runtime :passive
  emits :signal, radius: 3
end
