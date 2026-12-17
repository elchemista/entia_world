defmodule Playground.WoodlandLog do
  @moduledoc false
  use EntiaWorld.Subscriber, topics: [:walked]

  @impl true
  def handle_event(:walked, %{x: x}, meta) do
    {:ok, actor} = EntiaWorld.World.get(meta.world, meta.source)
    [{pid, _}] = Registry.lookup(EntiaWorld.Registry, {:walk_log, meta.world.db})
    send(pid, {:walked, x, meta.revision, actor.state.x})
    if x == 99, do: raise("notification failed")
  end
end
