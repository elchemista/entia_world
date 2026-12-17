defmodule EntiaWorld.Law do
  @moduledoc "Checks a proposed transition before any writes. Laws must be pure."
  @callback validate(EntiaWorld.Transition.t(), keyword()) :: :ok | {:error, term()}
end
