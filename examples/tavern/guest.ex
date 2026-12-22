defmodule Tavern.Guest do
  @moduledoc "A guest orders from a chair and pays at once. The dish comes when it is ready."
  use EntiaWorld.Actor, type: :guest
  ability Tavern.Sitting
  runtime :on_demand, idle_timeout: 1_000
  field :coins, :integer, default: 10, min: 0
  field :eaten, :list, default: []

  @impl true
  def authorize(_, who, %{id: id}) when who in [id, :house], do: :ok
  def authorize(_, _, _), do: {:error, :not_your_guest}

  action order(_, %{state: %{chair: chair}}) when not is_binary(chair), do: {:error, :sit_first}

  action order(%{dish: dish, price: price}, ctx), params: [dish: :string, price: :integer] do
    ctx
    |> set(:coins, ctx.state.coins - price)
    |> emit(:ordered, kitchen: "main", guest: ctx.id, dish: dish)
  end

  action eat(%{dish: dish}, ctx), do: set(ctx, :eaten, [dish | ctx.state.eaten])
end
