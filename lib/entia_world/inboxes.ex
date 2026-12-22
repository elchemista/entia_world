defmodule EntiaWorld.Inboxes do
  @moduledoc """
  Wakes the actors of some families when work arrives for them, also work that
  was waiting before a restart. EntiaDB owns the timers: no process stays here.

      children = [{EntiaWorld.Inboxes, fn -> [{world, :fort}, {world, :convoy}] end}]

  Place it after the supervisors of the actors it wakes. The function runs at
  every start, so a reopened database gets fresh handles.
  """
  alias EntiaWorld.{Runtime, World}

  @doc false
  def child_spec(families),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [families]}, restart: :transient}

  @spec start_link((-> [{World.t(), atom()}])) :: :ignore | {:error, term()}
  def start_link(families) do
    Enum.reduce_while(families.(), :ignore, fn {world, type}, :ignore ->
      case Runtime.listen(world, type) do
        {:ok, _} -> {:cont, :ignore}
        {:error, {:already_started, _}} -> {:cont, :ignore}
        {:error, reason} -> {:halt, {:error, {type, reason}}}
      end
    end)
  end
end
