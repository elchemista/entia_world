defmodule Tavern.Kitchen do
  @moduledoc "Hears every order and puts a dish on the fire. It sleeps while things cook."
  use EntiaWorld.Actor, type: :kitchen
  runtime :on_demand, idle_timeout: 1_000
  field :orders, :integer, default: 0
  field :cooking_ms, :integer, default: 300, min: 0

  on :ordered, run: :cook, at: :kitchen
  settles Tavern.Dish

  action cook(%{guest: guest, dish: name}, ctx) do
    number = ctx.state.orders + 1
    ready = DateTime.from_unix!((ctx.now + ctx.state.cooking_ms) * 1_000, :microsecond)
    key = "#{ctx.id}:#{number}"

    dish = %Tavern.Dish{
      id: key,
      unique_key: key,
      kitchen: ctx.id,
      guest: guest,
      name: name,
      due_at: ready
    }

    ctx |> set(:orders, number) |> set_deadline(dish)
  end
end
