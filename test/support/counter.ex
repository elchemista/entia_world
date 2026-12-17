defmodule Playground.Counter do
  @moduledoc false
  use EntiaWorld.Actor, type: :counter, version: 2
  ability Playground.Addition, scale: 2
  belongs_to :resident
  field :value, :integer, default: 0, min: 0
  field :secret, :map, default: %{enabled: true}, public: false
  field :status, :atom, default: :visible, in: [:visible, :hidden]
  field :x, :number, default: 0
  field :y, :number, default: 0
  command :move
  command :transfer
  command :delay
  command :register
  reacts_to :signal
  runtime :on_demand, idle_timeout: 250

  visual do
    sprite "counter.png"
    animation :moving, "move"
  end

  @impl true
  def migrate(1, %{old_value: value} = state) do
    state |> Map.delete(:old_value) |> Map.put(:value, value)
  end

  @impl true
  def authorize(:move, :owner, _), do: :ok
  def authorize(:move, _, _), do: {:error, :denied}
  def authorize(_, _, _), do: :ok

  @impl true
  def handle_activate(_, _), do: nil

  @impl true
  def handle_command(:move, %{x: x}, ctx), do: set(ctx, :x, x)

  def handle_command(:transfer, %{to: address, amount: amount}, ctx) do
    ctx |> set(:value, ctx.state.value - amount) |> deliver(address, :increment, amount: amount)
  end

  def handle_command(:delay, %{ms: ms}, ctx), do: schedule(ctx, :tick, after: ms)
  def handle_command(:register, %{pid: pid}, ctx), do: local(ctx, pid)

  @impl true
  def handle_info(:increment, ctx), do: set(ctx, :value, ctx.state.value + 1)

  @impl true
  def handle_event(:tick, _, ctx), do: set(ctx, :value, ctx.state.value + 1)

  @impl true
  def handle_message(:increment, %{amount: amount}, ctx) do
    if ctx.local do
      send(ctx.local, {:received, self()})

      receive do
        :continue -> :ok
      end
    end

    set(ctx, :value, ctx.state.value + amount)
  end

  def handle_message(:reject, _, _), do: {:error, :rejected}

  @impl true
  def handle_remove(:forbidden, _), do: {:error, :forbidden}
  def handle_remove(_, ctx), do: emit(ctx, :gone, id: ctx.id)
end
