defmodule EntiaWorld.Directory do
  @moduledoc """
  Rows in memory, each listed under every key somebody looks for it by: the
  place where it is, the cells it crosses, its owner. A reader pays for what it
  finds, never for the size of the world.

  One process owns the directory and changes one row at a time. Any process
  reads it. Keys are arbitrary terms. The rows are derived from committed state
  and rebuilt with their owner: a command reads the record again before it
  relies on what it found here.

      directory = Directory.new()
      Directory.put(directory, id, row, [{:at, harbour}, {:owner, player}])
      Directory.at(directory, {:at, harbour})
      #=> [row]
  """
  @enforce_keys [:table]
  defstruct [:table]

  @type t :: %__MODULE__{table: :ets.tid()}
  @type id :: term()
  @type key :: term()

  @spec new() :: t()
  def new do
    options = [:ordered_set, :protected, :compressed, read_concurrency: true]
    %__MODULE__{table: :ets.new(__MODULE__, options)}
  end

  @doc "Insert or move a row. Returns the row it replaces, or `nil`."
  @spec put(t(), id(), term(), [key()]) :: term()
  def put(%{table: table}, id, row, keys) do
    keys = Enum.uniq(keys)
    {previous, listed} = entry(table, id)

    # New keys first: a concurrent reader never misses a row that moves.
    :ets.insert(table, [
      {{:row, id}, row, keys} | for(key <- keys -- listed, do: {{:at, key, id}})
    ])

    Enum.each(listed -- keys, &:ets.delete(table, {:at, &1, id}))
    previous
  end

  @doc "Forget a row. Returns it, or `nil`."
  @spec delete(t(), id()) :: term()
  def delete(%{table: table}, id) do
    {previous, listed} = entry(table, id)
    Enum.each(listed, &:ets.delete(table, {:at, &1, id}))
    :ets.delete(table, {:row, id})
    previous
  end

  defp entry(table, id) do
    case :ets.lookup(table, {:row, id}) do
      [{_, row, keys}] -> {row, keys}
      [] -> {nil, []}
    end
  end

  @spec get(t(), id()) :: term()
  def get(%{table: table}, id), do: :ets.lookup_element(table, {:row, id}, 2, nil)

  @doc "Keys a row is listed under."
  @spec keys(t(), id()) :: [key()]
  def keys(%{table: table}, id), do: :ets.lookup_element(table, {:row, id}, 3, [])

  @doc "Identities listed under a key, in order."
  @spec ids(t(), key()) :: [id()]
  def ids(%{table: table}, key), do: :ets.select(table, [{{{:at, key, :"$1"}}, [], [:"$1"]}])

  @doc "Rows listed under a key, ordered by identity."
  @spec at(t(), key()) :: [term()]
  def at(directory, key), do: at_any(directory, [key])

  @doc "Rows listed under at least one of the keys, each once."
  @spec at_any(t(), Enumerable.t()) :: [term()]
  def at_any(%{table: table} = directory, keys) do
    for id <- keys |> Enum.flat_map(&ids(directory, &1)) |> Enum.uniq(),
        # The row can leave between the two reads.
        [{_, row, _}] <- [:ets.lookup(table, {:row, id})],
        do: row
  end
end
