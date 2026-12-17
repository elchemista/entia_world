defmodule Mining.Fleet do
  @moduledoc "Accepts ore from its assigned asteroid and resumes the return journey."
  use EntiaWorld.Actor, type: :fleet
  ability Examples.Position
  field :capacity, :integer, default: 2, min: 1
  field :cargo, :integer, default: 0, min: 0
  field :stock, :integer, default: 0, min: 0
  mission :mine, Mining.Expedition
  runtime :on_demand, idle_timeout: 50

  @impl true
  def handle_message(
        :loaded,
        %{amount: amount},
        %{from: source, mission: %{phase: :awaiting_cargo, data: %{target: source, duration: ms}}} =
          ctx
      ) do
    ctx |> set(:cargo, amount) |> phase(:returning, after: ms)
  end
end
