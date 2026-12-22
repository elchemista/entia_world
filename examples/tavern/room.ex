defmodule Tavern.Room do
  @moduledoc """
  What the innkeeper sees at a glance. One process follows the commits. Who sits
  at a table is a lookup, and the board is written again only when a guest or a
  dish has changed.
  """
  use GenServer
  alias EntiaDB.Ecto, as: Records
  alias EntiaWorld.{Directory, Tracked, World}

  def start_link(world), do: GenServer.start_link(__MODULE__, world)

  @doc "Names at a table, without asking the process."
  def at(directory, table), do: Directory.at(directory, {:table, table})
  def directory(room), do: GenServer.call(room, :directory)
  @doc "The board, with the parts that had to be written for this reading."
  def board(room), do: GenServer.call(room, :board)

  @impl true
  def init(world) do
    subs =
      for type <- [:chair, :guest, Records.type(Tavern.Dish)], into: %{} do
        {:ok, sub} = EntiaDB.subscribe(world.db, {:type, type})
        {sub.id, {type, sub}}
      end

    state = %{world: world, subs: subs, seats: Directory.new(), parts: Tracked.new()}
    {:ok, chairs} = World.find(world, type: :chair, limit: 1_000)
    Enum.each(chairs, &seat(state, &1.id, &1.state[:table], &1.state[:taken_by]))
    {:ok, state}
  end

  @impl true
  def handle_call(:directory, _, state), do: {:reply, state.seats, state}

  def handle_call(:board, _, state) do
    board =
      Tracked.run(state.parts, fn _ -> 60_000 end, fn ->
        %{
          purse: Tracked.keep(:purse, fn -> purse(state) end),
          on_the_fire: Tracked.keep(:fire, fn -> on_the_fire(state) end)
        }
      end)

    {:reply, {board, flush()}, state}
  end

  @impl true
  def handle_info({:delta, id, _, changes}, state) do
    {type, sub} = state.subs[id]
    Tracked.changed(state.parts, [type])
    if type == :chair, do: Enum.each(changes, &chair(state, elem(&1, 1)))
    EntiaDB.demand(sub)
    {:noreply, state}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp chair(state, {:object, _, id}) do
    case World.get(state.world, {:chair, id}) do
      {:ok, chair} -> seat(state, id, chair.state[:table], chair.state[:taken_by])
      {:error, :not_found} -> Directory.delete(state.seats, id)
    end
  end

  defp seat(state, id, _, nil), do: Directory.delete(state.seats, id)
  defp seat(state, id, table, name), do: Directory.put(state.seats, id, name, [{:table, table}])

  defp purse(state) do
    written(:purse, :guest)
    {:ok, guests} = World.find(state.world, type: :guest, limit: 1_000)
    guests |> Enum.map(& &1.state.coins) |> Enum.sum()
  end

  defp on_the_fire(state) do
    written(:on_the_fire, Records.type(Tavern.Dish))
    {:ok, rows} = Records.records(state.world.db, Tavern.Dish)
    for {%{status: "pending", name: name}, _} <- rows, do: name
  end

  # Only to show the reader what was computed.
  defp written(part, type) do
    Process.put(:written, [part | Process.get(:written, [])])
    Tracked.read(type)
  end

  defp flush, do: Enum.sort(Process.delete(:written) || [])
end
