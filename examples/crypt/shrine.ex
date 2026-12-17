defmodule Crypt.Shrine do
  use EntiaWorld.Actor, type: :shrine
  ability Examples.Position
  runtime :passive
  emits :holy_light, radius: 5, bonus: 4
end
