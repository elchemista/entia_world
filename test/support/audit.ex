defmodule Playground.Audit do
  @moduledoc false
  use EntiaWorld.Law, requires: [:gold]
  @impl true
  def validate(%{state: %{gold: 9}, changes: %{gold: 9}}, _), do: {:error, :audit}
  def validate(_, _), do: :ok
end
