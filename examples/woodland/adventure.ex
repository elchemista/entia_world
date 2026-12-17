defmodule Woodland.Adventure do
  @moduledoc "Content shared by worlds that enable woodland exploration."
  use EntiaWorld.Extension

  actor Woodland.Ranger
  actor Woodland.Grove
  item Woodland.Boots
  item Woodland.Tonic
  catalog :recipe, discover: Woodland.Herbs
  placement Woodland.Forest
  sensor Woodland.Sight
  recovery Woodland.RestoreSight
end
