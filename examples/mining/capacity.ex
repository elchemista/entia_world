defmodule Mining.Capacity do
  @moduledoc "Rejects cargo that exceeds a fleet’s capacity."
  @behaviour EntiaWorld.Law
  @impl true
  def validate(%{state: %{cargo: cargo, capacity: limit}}, _) when cargo > limit,
    do: {:error, :overloaded}

  def validate(_, _), do: :ok
end
