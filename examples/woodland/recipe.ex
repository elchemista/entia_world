defmodule Woodland.Recipe do
  @moduledoc "An opt-in catalog entry discovered through the compiled protocol."
  use EntiaWorld.Catalog, kind: :recipe, pack: Woodland.Herbs, key: "tonic"
  def ingredients, do: [:mint, :water]
end
