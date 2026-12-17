defmodule Playground.Policy do
  @moduledoc false
  @behaviour EntiaWorld.Law
  @impl true
  def validate(%{state: %{value: v}}, opts) do
    if v <= opts[:limit], do: :ok, else: {:error, :limit}
  end

  def validate(_, _), do: :ok

  def visible?(_, %{state: %{status: :hidden}}), do: false
  def visible?(_, _), do: true
end
