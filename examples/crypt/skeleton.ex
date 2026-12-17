defmodule Crypt.Skeleton do
  @moduledoc "Takes additional damage near a shrine and rewards its attacker on defeat."
  use EntiaWorld.Actor, type: :skeleton
  alias EntiaWorld.World

  ability Examples.Position
  field :hp, :integer, default: 20
  reacts_to :holy_light

  @impl true
  def handle_message(:hit, %{damage: damage}, ctx) do
    {:ok, effects} = World.effects(ctx)
    bonus = Enum.sum_by(effects, fn effect -> effect.options[:bonus] end)
    hp = ctx.state.hp - damage - bonus

    if hp > 0 do
      set(ctx, :hp, hp)
    else
      ctx |> deliver(ctx.from, :victory, xp: 10) |> remove(:defeated)
    end
  end
end
