defmodule EntiaWorld.Tracked do
  @moduledoc """
  Values computed from many records, kept until one of the records they were
  read from changes. Nobody lists the dependencies: every reader reports the
  type it reads with `read/1`, and a value remembers what was read for it.

  The owner of a screen or of an actor runs its computation in `run/3` and wraps
  each part in `keep/2`. After a commit it names the types that changed and runs
  the same code again: only the parts that read those types are computed.

      parts = Tracked.new()
      Tracked.run(parts, fn type -> if type in subscribed, do: 60_000, else: 0 end, fn ->
        %{ships: Tracked.keep(:ships, fn -> ships(id) end),
          load: Tracked.keep(:load, fn -> id |> ships() |> total() end)}
      end)
      Tracked.changed(parts, [Ship])

  A part sees only its key: what it needs from another part it asks for inside
  its own function, never through a variable computed outside.

  Outside `run/3` everything is computed, so shared code can use `keep/2` freely.
  """
  @reads {__MODULE__, :reads}
  @running {__MODULE__, :running}

  @enforce_keys [:table]
  defstruct [:table]

  @type t :: %__MODULE__{table: :ets.tid()}
  @typedoc "How long a value that read this type can be kept, in ms. Zero: never."
  @type lifetime :: (term() -> non_neg_integer())

  @doc "An empty set of parts, owned by the calling process."
  @spec new() :: t()
  def new, do: %__MODULE__{table: :ets.new(__MODULE__, [:set, :protected, :compressed])}

  @spec close(t()) :: :ok
  def close(%{table: table}) do
    :ets.delete(table)
    :ok
  end

  @doc "A part expires with its shortest-lived type or the earliest expiry of a part it used."
  @spec run(t(), lifetime(), (-> value)) :: value when value: var
  def run(%{table: table}, lifetime, fun) do
    outer = Process.put(@running, {table, lifetime})

    try do
      fun.()
    after
      restore(@running, outer)
    end
  end

  @doc "The kept value of a part, computed when missing."
  @spec keep(term(), (-> value)) :: value when value: var
  def keep(key, fun) do
    case Process.get(@running) do
      nil -> fun.()
      {table, lifetime} -> keep(table, lifetime, key, fun)
    end
  end

  defp keep(table, lifetime, key, fun) do
    now = System.monotonic_time(:millisecond)

    case :ets.lookup(table, key) do
      [{_, until, reads, value}] when until > now ->
        replay(reads)
        expires_by(until)
        value

      _ ->
        {value, reads, inherited} = capture_reads(fun)
        kept = reads |> Enum.map(lifetime) |> Enum.min(fn -> :infinity end)
        expires = min(until(now, kept), inherited)
        expires_by(expires)
        store(table, {key, expires, reads, value})
        value
    end
  end

  # An atom sorts after every number: a value without reads never expires.
  defp until(_, :infinity), do: :infinity
  defp until(now, kept), do: now + kept

  defp store(table, {key, until, _, _} = entry) do
    if until == :infinity or until > System.monotonic_time(:millisecond),
      do: :ets.insert(table, entry),
      else: :ets.delete(table, key)
  end

  @doc "Forget the parts that read one of these types."
  @spec changed(t(), Enumerable.t()) :: :ok
  def changed(%{table: table}, types) do
    types = MapSet.new(types)

    for {key, reads} <- :ets.select(table, [{{:"$1", :_, :"$2", :_}, [], [{{:"$1", :"$2"}}]}]),
        Enum.any?(reads, &MapSet.member?(types, &1)),
        do: :ets.delete(table, key)

    :ok
  end

  @doc "Forget everything."
  @spec clear(t()) :: :ok
  def clear(%{table: table}) do
    :ets.delete_all_objects(table)
    :ok
  end

  @doc "Report that the caller reads records of a type."
  @spec read(term()) :: :ok
  def read(type) do
    with {reads, until} <- Process.get(@reads),
         do: Process.put(@reads, {Map.put(reads, type, true), until})

    :ok
  end

  defp expires_by(expiry) do
    with {reads, until} <- Process.get(@reads),
         do: Process.put(@reads, {reads, min(until, expiry)})

    :ok
  end

  @doc "Run a function and return its value with the types it read, for a cache shared by parts."
  @spec capture((-> value)) :: {value, [term()]} when value: var
  def capture(fun) do
    {value, reads, _} = capture_reads(fun)
    {value, reads}
  end

  defp capture_reads(fun) do
    outer = Process.put(@reads, {%{}, :infinity})

    try do
      value = fun.()
      {reads, until} = Process.get(@reads)
      {value, Map.keys(reads), until}
    after
      restore(@reads, merge_reads(outer, Process.get(@reads)))
    end
  end

  defp merge_reads(nil, _), do: nil
  defp merge_reads({outer, a}, {inner, b}), do: {Map.merge(outer, inner), min(a, b)}

  @doc """
  Run a function and report only these types, whatever it reads. For a value
  that may lag behind the rest until one of them changes or its lifetime ends.
  """
  @spec only([term()], (-> value)) :: value when value: var
  def only(types, fun) do
    outer = Process.delete(@reads)

    try do
      fun.()
    after
      restore(@reads, outer)
      Enum.each(types, &read/1)
    end
  end

  @doc "Report the reads of a value taken from a cache."
  @spec replay([term()]) :: :ok
  def replay(reads), do: Enum.each(reads, &read/1)

  @doc "Whether reads are being recorded."
  @spec recording?() :: boolean()
  def recording?, do: Process.get(@reads) != nil

  defp restore(key, nil), do: Process.delete(key)
  defp restore(key, value), do: Process.put(key, value)
end
