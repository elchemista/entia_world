defmodule Tavern.Sitting do
  @moduledoc "Whoever has legs can sit. Guests and cats share the same rules."
  use EntiaWorld.Ability
  field :chair, :string

  action sit(_, %{state: %{chair: chair}}) when is_binary(chair), do: {:error, :already_sitting}

  action sit(%{chair: chair}, ctx), params: [chair: :string] do
    ctx |> set(:chair, chair) |> emit(:sat_down, chair: chair)
  end

  action stand_up(%{state: %{chair: chair}} = ctx) when is_binary(chair) do
    ctx |> set(:chair, nil) |> emit(:stood_up, chair: chair)
  end

  action stand_up(_), do: {:error, :not_sitting}
end
