defmodule Realm.Empire do
  @moduledoc "A resident actor that tracks connected sessions and receives offline tribute."
  use EntiaWorld.Actor, type: :empire
  runtime :resident
  ability Examples.Position
  ability Realm.Treasury

  @impl true
  def handle_activate(_state, _ctx), do: %{}

  @impl true
  def handle_call(:join, {pid, _}, sessions) do
    sessions = Map.put_new_lazy(sessions, pid, fn -> Process.monitor(pid) end)
    {:reply, :ok, sessions}
  end

  def handle_call(:sessions, _, sessions), do: {:reply, map_size(sessions), sessions}

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _}, ctx) do
    if ctx.local[pid] == ref, do: local(ctx, Map.delete(ctx.local, pid)), else: ctx
  end

  @impl true
  def handle_message(:tribute, %{gold: amount}, ctx) when amount > 0 do
    set(ctx, :gold, ctx.state.gold + amount)
  end
end
