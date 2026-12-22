defmodule Playground.Fort do
  @moduledoc false
  use EntiaWorld.Actor, type: :fort
  runtime :on_demand, idle_timeout: 50
  trait :atomic_mail
  field :name, :string

  @impl true
  def handle_message("deadline", %{"id" => id}, ctx) do
    EntiaWorld.Deadlines.deliver(ctx.world, Playground.Timer, id)
    ctx
  end
end
