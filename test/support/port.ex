defmodule Playground.Port do
  @moduledoc false
  use EntiaWorld.Actor, type: :port
  runtime :on_demand, idle_timeout: 60
  field :guests, :list, default: []
  field :crew, :integer, default: 0
  field :open, :boolean, default: true
  field :gone, :integer, default: 0

  on :docked, run: :berth, at: :port, from: :ship, now: true
  on :docked, run: :welcome, at: :port
  on :left, run: :farewell, at: :ports
  on :pong, run: :pong, at: :port, now: true

  action berth(_, %{state: %{open: false}}), do: {:error, :port_closed}

  action berth(%{source: {:ship, id}, crew: crew}, ctx) do
    ctx |> set(:guests, [id | ctx.state.guests]) |> set(:crew, crew)
  end

  action welcome(%{source: {_, id}}, ctx), do: emit(ctx, :welcomed, ship: id, text: "hello")

  action farewell(%{ship: id}, ctx) do
    ctx |> set(:guests, ctx.state.guests -- [id]) |> set(:gone, ctx.state.gone + 1)
  end

  action close(ctx), do: set(ctx, :open, false)
  action pong(%{ship: id}, ctx), do: emit(ctx, :ping, ship: id)
end
