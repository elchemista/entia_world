defmodule Mining.Asteroid do
  @moduledoc "Divides finite ore between incoming fleets and retires after the last pickup."
  use EntiaWorld.Actor, type: :asteroid
  ability Examples.Position
  field :ore, :integer, min: 0, required: true
  # This example knows the participating fleet count. Answer every reservation
  # even if it gets zero ore. Removal cancels any remaining mailbox entries.
  field :incoming, :integer, min: 0, required: true
  runtime :on_demand, idle_timeout: 100

  @impl true
  def handle_message(:extract, %{capacity: capacity}, %{from: {:fleet, _}} = ctx)
      when capacity > 0 do
    amount = min(ctx.state.ore, capacity)
    remaining = ctx.state.ore - amount

    incoming = ctx.state.incoming - 1

    ctx =
      ctx
      |> set(:ore, remaining)
      |> set(:incoming, incoming)
      |> deliver(ctx.from, :loaded, amount: amount)

    if remaining == 0 and incoming == 0, do: remove(ctx, :depleted), else: ctx
  end
end
