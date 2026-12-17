defmodule Realm.Trade do
  @moduledoc "Registers empires and markets together."
  use EntiaWorld.Extension
  actor Realm.Empire
  actor Realm.Market
end
