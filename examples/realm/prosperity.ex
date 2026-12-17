defmodule Realm.Prosperity do
  @moduledoc "Adds four gold to a nearby empire’s collection."
  use EntiaWorld.Effect
  targets [:empire]
  modifier :gold, :add, 4
end
