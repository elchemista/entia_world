defmodule Bench.Agent do
  use EntiaWorld.Actor, type: :agent
  field :x, :integer, required: true
  field :y, :integer, required: true
  field :history, :list, public: false
  command :move, params: [x: :integer]

  @impl true
  def handle_command(:move, %{x: x}, ctx), do: set(ctx, :x, x)
end
