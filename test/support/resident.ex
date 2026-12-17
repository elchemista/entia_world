defmodule Playground.Resident do
  @moduledoc false
  use EntiaWorld.Actor, type: :resident
  runtime :resident, idle_timeout: 10
  has_many :counter
  field :ticks, :integer, default: 0
  @impl true
  def handle_event(:tick, _, ctx), do: set(ctx, :ticks, ctx.state.ticks + 1)

  @impl true
  def handle_call({:report_idle, caller}, _, _local), do: {:reply, :ok, caller}

  @impl true
  def handle_idle(caller) do
    if caller, do: send(caller, {:idle, self()})
    :passivate
  end
end
