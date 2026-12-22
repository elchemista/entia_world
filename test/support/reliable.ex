defmodule Playground.Reliable do
  @moduledoc false
  use EntiaWorld.Actor, type: :node
  runtime :resident
  field :value, :integer, default: 0, min: 0
  command :add

  @impl true
  def handle_command(:add, %{by: n}, ctx), do: set(ctx, :value, ctx.state.value + n)

  @impl true
  def handle_message(:add, %{by: n}, ctx), do: set(ctx, :value, ctx.state.value + n)
  def handle_message(:poison, _, _), do: raise("poison")

  @impl true
  def handle_call(:ping, _, local), do: {:reply, :pong, local}
end
