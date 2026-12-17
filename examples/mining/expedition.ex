defmodule Mining.Expedition do
  @moduledoc "Persists the journey to the asteroid, extraction, return and unloading."
  @behaviour EntiaWorld.Mission
  import EntiaWorld.Transition

  @impl true
  def start(%{target: target, duration: ms}, ctx) do
    phase(ctx, :outbound, after: ms, data: %{target: target, duration: ms})
  end

  @impl true
  def handle_event(:outbound, data, ctx) do
    ctx |> set(:x, 32) |> phase(:extracting, after: data.duration)
  end

  def handle_event(:extracting, data, ctx) do
    ctx |> phase(:awaiting_cargo) |> deliver(data.target, :extract, capacity: ctx.state.capacity)
  end

  def handle_event(:returning, _, ctx) do
    ctx |> set(:x, 0) |> phase(:unloading, after: 0)
  end

  def handle_event(:unloading, _, ctx) do
    ctx
    |> set(:stock, ctx.state.stock + ctx.state.cargo)
    |> set(:cargo, 0)
    |> emit(:unloaded, id: ctx.id, amount: ctx.state.cargo)
    |> complete()
  end
end
