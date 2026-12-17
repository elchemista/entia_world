defmodule Crypt.Knight do
  @moduledoc "Spends stamina to strike and receives experience after a victory."
  use EntiaWorld.Actor, type: :knight
  ability Examples.Position
  field :stamina, :integer, default: 5, min: 0
  field :xp, :integer, default: 0
  command :strike

  @impl true
  def handle_command(:strike, %{target: target}, ctx) do
    ctx
    |> set(:stamina, ctx.state.stamina - 1)
    |> deliver(target, :hit, damage: 8)
  end

  @impl true
  def handle_message(:victory, %{xp: xp}, ctx) do
    set(ctx, :xp, ctx.state.xp + xp)
  end
end
