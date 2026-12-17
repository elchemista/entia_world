defmodule Woodland.RestoreSight do
  @moduledoc "Repair zero sight in a bounded sample of rangers using their normal command path."
  @behaviour EntiaWorld.Recovery
  alias EntiaWorld.{Actor, World}

  @impl true
  def scan(world, limit) do
    {:ok, players} = World.find(world, type: :ranger, limit: limit)

    for player <- players,
        player.state.sight == 0,
        do: {Actor.address(player), :restore_sight, %{}}
  end
end
