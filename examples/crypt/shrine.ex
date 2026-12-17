defmodule Crypt.Shrine do
  @moduledoc "A passive source of holy light within five tiles."
  use EntiaWorld.Actor, type: :shrine
  ability Examples.Position
  runtime :passive
  emits :holy_light, radius: 5, bonus: 4
end
