defmodule EntiaWorld.Zone do
  @moduledoc """
  A passive region with a center, bounded radius and the `:zone` trait.
  Declare influences with `emits MyEffect, radius: :radius`.
  """

  defmacro __using__(opts) do
    max_radius = Keyword.fetch!(opts, :max_radius)

    quote do
      use EntiaWorld.Actor, unquote(Keyword.delete(opts, :max_radius))
      runtime :passive
      trait :zone
      field :x, :number, required: true
      field :y, :number, required: true
      field :radius, :number, min: 0, max: unquote(max_radius), required: true
    end
  end
end
