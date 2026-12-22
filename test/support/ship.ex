defmodule Playground.Ship do
  @moduledoc false
  use EntiaWorld.Actor, type: :ship
  ability Playground.Hold
  field :port, :id
  field :fuel, :integer, default: 10, min: 0
  field :log, :list, default: []

  @impl true
  def authorize(:dock, :pirate, _), do: {:error, :forbidden}
  def authorize(_, _, _), do: :ok

  action dock(%{port: port}, ctx), params: [port: :id] do
    ctx |> set(:port, port) |> emit(:docked, port: port, crew: 5)
  end

  @impl true
  def handle_message(:dock, params, ctx), do: dock(ctx, params)

  action welcome(params, ctx), do: emit(ctx, :welcomed, params)

  action burn(%{fuel: fuel}, %{state: %{fuel: left}}) when fuel > left do
    {:error, :no_fuel}
  end

  action burn(%{fuel: fuel}, ctx) do
    set(ctx, :fuel, ctx.state.fuel - fuel)
  end

  # Two actions in one transition.
  action sail(%{port: port, fuel: fuel}, ctx) do
    with %{} = ctx <- burn(ctx, fuel: fuel), do: dock(ctx, port: port)
  end

  action leave(ctx) do
    ctx |> set(:port, nil) |> emit(:left, ports: [ctx.state.port, 404], ship: ctx.id)
  end

  on :welcomed, run: :note, at: :ship
  on :ping, run: :ping, at: :ship, now: true

  action note(%{text: text}, ctx), params: [text: :string] do
    set(ctx, :log, [text | ctx.state.log])
  end

  action ping(_, ctx), do: emit(ctx, :pong, port: 7, ship: ctx.id)
end
