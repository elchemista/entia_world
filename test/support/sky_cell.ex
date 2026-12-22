defmodule Playground.SkyCell do
  @moduledoc false
  @behaviour EntiaWorld.CellView
  alias EntiaWorld.Families

  @impl true
  def load(pid, key, _) do
    view = Playground.Sky.lookup(pid)
    :ok = Families.prepare(Playground.Sky.name(pid))
    ids = view |> Families.candidates(key) |> Enum.flat_map(&Families.members(view, &1))
    {:ok, found, rev} = EntiaDB.fetch(:persistent_term.get({__MODULE__, pid}), :body, ids)
    rows = for {_, _, row} <- found, do: row

    if Enum.any?(rows, &(&1["name"] == "broken")),
      do: {:error, :broken},
      else: {:ok, %{rows: Map.new(Enum.zip(ids, rows))}, rev}
  end

  @impl true
  def diff(old, new) do
    put = for {id, row} <- new.rows, old.rows[id] != row, into: %{}, do: {id, row}
    gone = Map.keys(old.rows) -- Map.keys(new.rows)
    %{from_version: old.version, version: new.version, put: put, gone: gone}
  end

  @impl true
  def merge([first | rest]) do
    {:ok,
     Enum.reduce(rest, first, fn next, acc ->
       put = acc.put |> Map.drop(next.gone) |> Map.merge(next.put)
       gone = Enum.uniq((acc.gone -- Map.keys(next.put)) ++ next.gone)
       %{acc | version: next.version, put: put, gone: gone}
     end)}
  end

  @impl true
  def compact(packet), do: %{ids: Map.keys(packet.rows)}
  @impl true
  def publish(pid, _, message), do: send(pid, message)
  @impl true
  def supervisor(pid), do: {:via, Registry, {EntiaWorld.Registry, {:sky_cells, pid}}}
end
