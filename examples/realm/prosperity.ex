defmodule Realm.Prosperity do
  use EntiaWorld.Effect
  targets [:empire]
  modifier :gold, :add, 4
end
