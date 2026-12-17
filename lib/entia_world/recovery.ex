defmodule EntiaWorld.Recovery do
  @moduledoc """
  Bounded, explicitly invoked integrity checks. Each check proposes commands
  for actors. The command handler must recheck the issue against current state.
  A scan should bound database work by the supplied limit.
  """
  alias EntiaWorld.{Actor, World}
  @callback scan(World.t(), pos_integer()) :: [{Actor.address(), atom(), Actor.params()}]

  def run(world, limit) when is_integer(limit) and limit in 1..1000 do
    World.definition(world).recovery_checks
    |> Stream.flat_map(& &1.scan(world, limit))
    |> Stream.take(limit)
    |> Enum.map(fn {address, command, params} ->
      result =
        with {:ok, actor} <- World.get(world, address) do
          Actor.command(actor, command, params, as: :recovery)
        end

      {address, result}
    end)
  end

  def run(_, _), do: {:error, :invalid_limit}
end
