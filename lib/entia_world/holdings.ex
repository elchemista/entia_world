defmodule EntiaWorld.Holdings do
  @moduledoc """
  What one actor owns, kept in memory for as long as the actor lives.

  The owner loads its typed records once, then applies the changes EntiaDB
  sends for its group. Any process reads them from ETS without a message.
  EntiaDB stays the authority: commands read and validate the stored records,
  and a restarted owner loads them again.

  Values computed from the records are kept too. `derive/4` names the schema a
  value depends on: it is computed once and again only after a record of that
  schema changes. Nothing is recomputed per read.

      holdings = Holdings.open(db, {:player, id}, [House, {Loan, &(&1.status == "open")}])
      {:ok, rows, revision} = EntiaDB.snapshot(db, selector, delivery: :reference)
      :ok = Holdings.load(holdings, rows, revision)
      {:ok, sub} = EntiaDB.subscribe(db, selector, since: revision, delivery: :reference)
      # on {:delta, _, revision, changes}
      changed = Holdings.apply_changes(holdings, changes, revision)
  """
  alias EntiaDB.Ecto, as: Objects
  @compile {:no_warn_undefined, EntiaDB.Ecto}

  @enforce_keys [:table, :derived, :types, :touched, :limit]
  defstruct [:table, :derived, :types, :touched, :limit]

  # Keys can carry unbounded context, such as a set of active items.
  @max_derived 1_024

  @type keep :: (struct() -> boolean())
  @type t :: %__MODULE__{
          table: :ets.tid(),
          derived: :ets.tid(),
          types: %{String.t() => {module(), keep()}},
          touched: :atomics.atomics_ref(),
          limit: pos_integer()
        }
  @type change :: {module(), EntiaDB.key()}

  @doc """
  Create empty holdings owned and registered by the calling process. At most
  `:max_derived` computed values are kept, 1,024 by default.
  """
  @spec open(EntiaDB.db(), term(), [module() | {module(), keep()}], keyword()) :: t()
  def open(db, name, schemas, opts \\ []) do
    types =
      Map.new(schemas, fn
        {schema, keep} -> {Objects.type(schema), {schema, keep}}
        schema -> {Objects.type(schema), {schema, fn _ -> true end}}
      end)

    holdings = %__MODULE__{
      types: types,
      limit: Keyword.get(opts, :max_derived, @max_derived),
      touched: :atomics.new(1, []),
      # Ordered, so the records of one schema are read by prefix.
      table:
        :ets.new(__MODULE__, [:ordered_set, :protected, :compressed, read_concurrency: true]),
      derived: :ets.new(__MODULE__, [:set, :public, :compressed, read_concurrency: true])
    }

    {:ok, _} = Registry.register(EntiaWorld.Registry, {__MODULE__, db, name}, holdings)
    holdings
  end

  @doc "Read handles of a running owner, or `nil`."
  @spec fetch(EntiaDB.db(), term()) :: t() | nil
  def fetch(db, name) do
    case Registry.lookup(EntiaWorld.Registry, {__MODULE__, db, name}) do
      [{_, %__MODULE__{} = holdings}] -> holdings
      [] -> nil
    end
  end

  @doc "Replace everything with a snapshot, at start or after a lost delivery."
  @spec load(t(), [{EntiaDB.identity(), term()}], EntiaDB.revision()) :: :ok
  def load(holdings, rows, revision) do
    entries =
      for {{:object, type, id}, ref} <- rows, row = decode(holdings, type, ref), into: %{} do
        {{schema(holdings, type), id}, row}
      end

    for [schema, id] <- :ets.match(holdings.table, {{:row, :"$1", :"$2"}, :_}),
        not is_map_key(entries, {schema, id}),
        do: :ets.delete(holdings.table, {:row, schema, id})

    :ets.insert(
      holdings.table,
      for({{schema, id}, row} <- entries, do: {{:row, schema, id}, row})
    )

    invalidate(holdings, for({_, {schema, _}} <- holdings.types, do: schema))
    :ets.insert(holdings.table, {:revision, revision})
    :ok
  end

  @doc "Apply a delta. Returns the held records it touched, removed ones included."
  @spec apply_changes(t(), [tuple()], EntiaDB.revision()) :: [change()]
  def apply_changes(holdings, changes, revision) do
    changed = for change <- changes, touched = apply_change(holdings, change), do: touched
    invalidate(holdings, changed |> Enum.map(&elem(&1, 0)) |> Enum.uniq())
    :ets.insert(holdings.table, {:revision, revision})
    changed
  end

  defp apply_change(holdings, change) do
    {{:object, type, id}, ref} = target(change)
    if schema = schema(holdings, type), do: hold(holdings, {:row, schema, id}, type, ref)
  end

  defp hold(%{table: table} = holdings, {:row, schema, id} = key, type, ref) do
    case ref && decode(holdings, type, ref) do
      nil ->
        if :ets.take(table, key) != [], do: {schema, id}

      row ->
        :ets.insert(table, {key, row})
        {schema, id}
    end
  end

  defp target({:exit, key}), do: {key, nil}
  defp target({:enter, key, ref}), do: {key, ref}
  defp target({:change, key, ref, _}), do: {key, ref}

  defp schema(%{types: types}, type) do
    with {schema, _} <- types[type], do: schema
  end

  defp decode(%{types: types}, type, ref) do
    with {schema, keep} <- types[type],
         row = Objects.load(schema, EntiaDB.Ref.to_map(ref)),
         true <- keep.(row) do
      row
    else
      _ -> nil
    end
  end

  # Rows change before the generation: a value computed across a change is
  # stored under the old one and never read.
  defp invalidate(holdings, schemas) do
    for schema <- schemas do
      :ets.update_counter(holdings.table, {:generation, schema}, 1, {{:generation, schema}, 0})
      :ets.match_delete(holdings.derived, {{schema, :_, :_}, :_})
    end
  end

  @doc "Revision of the last change applied, or `nil` before the first load."
  @spec revision(t()) :: EntiaDB.revision() | nil
  def revision(%{table: table}), do: :ets.lookup_element(table, :revision, 2, nil)

  @doc """
  Announce a commit that concerns these holdings, before its caller is answered.
  Until the owner applies it, `current?/1` sends readers to the database.
  """
  @spec touch(t(), EntiaDB.revision()) :: :ok
  def touch(%{touched: touched} = holdings, revision) do
    known = :atomics.get(touched, 1)

    if revision > known and :atomics.compare_exchange(touched, 1, known, revision) != :ok,
      do: touch(holdings, revision),
      else: :ok
  end

  @doc "Whether every announced commit, and `revision` if given, has been applied."
  @spec current?(t(), EntiaDB.revision()) :: boolean()
  def current?(holdings, revision \\ 0) do
    applied = revision(holdings)
    is_integer(applied) and applied >= max(revision, :atomics.get(holdings.touched, 1))
  end

  @doc """
  Record that the group has no other change up to `revision`. The owner calls it
  after draining its subscription: a commit may announce more than it changes.
  """
  @spec advance(t(), EntiaDB.revision()) :: :ok
  def advance(holdings, revision) do
    if revision > (revision(holdings) || 0),
      do: :ets.insert(holdings.table, {:revision, revision})

    :ok
  end

  @doc "Whether records of a schema are held."
  @spec holds?(t(), module()) :: boolean()
  def holds?(%{types: types}, schema), do: match?({^schema, _}, types[Objects.type(schema)])

  @doc "All held records of a schema, ordered by identity."
  @spec all(t(), module()) :: [struct()]
  def all(%{table: table}, schema),
    do: :ets.select(table, [{{{:row, schema, :_}, :"$1"}, [], [:"$1"]}])

  @spec get(t(), module(), EntiaDB.key()) :: struct() | nil
  def get(%{table: table}, schema, id), do: :ets.lookup_element(table, {:row, schema, id}, 2, nil)

  @doc "A value that depends on the records of `schema`, computed once per change of them."
  @spec derive(t(), module(), term(), (-> value)) :: value when value: var
  def derive(%{table: table, derived: derived, limit: limit}, schema, key, fun) do
    key = {schema, :ets.lookup_element(table, {:generation, schema}, 2, 0), key}

    case :ets.lookup(derived, key) do
      [{_, value}] ->
        value

      [] ->
        value = fun.()
        if :ets.info(derived, :size) >= limit, do: :ets.delete_all_objects(derived)
        :ets.insert(derived, {key, value})
        value
    end
  end
end
