defmodule Bench.Agent do
  @moduledoc "Moves on the grid while keeping its history private."
  use EntiaWorld.Actor, type: :agent
  field :x, :integer, required: true
  field :y, :integer, required: true
  field :history, :list, public: false
  command :move, params: [x: :integer]

  @impl true
  def handle_command(:move, %{x: x}, ctx), do: set(ctx, :x, x)
end
