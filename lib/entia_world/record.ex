defmodule EntiaWorld.Record do
  @moduledoc """
  Bind an actor to an existing EntiaDB.Ecto record. No shadow actor object
  is created. The record's primary key and native revision are authoritative.
  The actor declares the fields it owns. Extra columns are preserved.

  Options on `use EntiaWorld.Actor, record: [...]` include the record schema,
  an address prefix, field aliases, excluded fields, an optional opaque
  mission column, a changeset function and a derivation function. Schema
  macros can supply fields as a list of {name, type, options} declarations
  in the record binding. They participate in normal actor validation.

  An alias names a relationship, so actions cannot write it. List in `movable:`
  those that a rule may change, such as the wagon a crate is loaded on.
  """
  alias EntiaDB.Ecto, as: Objects
  alias EntiaWorld.{Actor, Definition, World}
  @compile {:no_warn_undefined, EntiaDB.Ecto}

  @callback load_record(World.t(), module(), struct(), EntiaDB.revision() | nil) ::
              {:ok, map(), term()} | {:error, term()}
  @callback stage_record(Actor.t(), EntiaWorld.Transition.t(), keyword()) ::
              {:ok, EntiaWorld.Transition.t()} | {:error, term()}

  @doc false
  def binding_for(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :__actor_record__, 0),
      do: module.__actor_record__()
  end

  @doc false
  def identity(%{record: %{} = row}), do: Objects.identity(row)

  @doc """
  Command the actor bound to a record. Only the identity comes from the
  supplied struct. Ownership is checked again on the current transaction's
  record before running the ability. A supplied timestamp is also available
  to the command at the original precision.
  """
  @spec command!(World.t(), struct(), term(), atom(), map(), keyword()) ::
          EntiaWorld.Transition.t()
  def command!(world, %schema{} = row, from, name, params, opts \\ []) do
    binding = binding_for(schema)
    unless binding && binding[:schema] == schema, do: raise(ArgumentError, "unbound actor record")
    owner = owner!(row, opts[:owner], from)
    address = address(row)
    params = if at = opts[:at], do: Map.put(params, :at, at), else: params

    now =
      case Map.get(params, :at) do
        %DateTime{} = at -> DateTime.to_unix(at, :millisecond)
        _ -> opts[:now]
      end

    request = {:command, name, params, from}
    Actor.transition!(world, address, request, Keyword.merge(opts, now: now, owner: owner))
  end

  defp owner!(_, nil, _), do: nil

  defp owner!(row, field, from) do
    if is_nil(from) or Map.fetch(row, field) != {:ok, from},
      do: EntiaDB.Transaction.rollback(:not_found)

    {field, from}
  end

  @doc "Return the command reply and the staged record together."
  @spec change!(World.t(), struct(), term(), atom(), map(), keyword()) :: {term(), struct()}
  def change!(world, row, from, name, params, opts \\ []) do
    ctx = command!(world, row, from, name, params, opts)
    {ctx.reply, ctx.record}
  end

  @doc """
  Insert a server-validated schema struct in a world transaction, running the
  actor's create callback, laws and outbox atomically. A create never replaces
  an existing identity. The returned transition contains the final record.
  """
  @spec insert!(World.t(), atom(), struct(), map()) :: EntiaWorld.Transition.t()
  def insert!(world, type, %schema{} = row, params \\ %{}) do
    alias EntiaDB.Transaction

    unless Transaction.database() == world.db and not is_nil(world.db),
      do: raise(ArgumentError, "world transaction required")

    spec = World.definition!(world, type)
    binding = binding_for(spec.module)
    unless binding && binding[:schema] == schema, do: raise(ArgumentError, "wrong actor record")
    if World.permitted?(world, type) != :ok, do: Transaction.rollback(:actor_not_allowed)

    # The commit checks a key that this transaction has not seen. Do not mark
    # it as read: a later read after a savepoint would find it missing.
    key = Objects.key(row)

    if key && (is_map_key(Transaction.pending(schema), key) or known?(schema, key)),
      do: Transaction.rollback(:already_exists_or_removed)

    saved = Objects.stage_record(row, :insert, binding)
    id = Objects.key(saved)

    with {:ok, actor} <- load(world, type, address(binding, id), saved, nil, binding),
         {:ok, ctx} <- EntiaWorld.Runtime.stage(actor, {:create, :create, params, nil}, []) do
      ctx
    else
      {:error, reason} -> Transaction.rollback(reason)
    end
  end

  defp known?(schema, key),
    do: match?({_, %{}}, EntiaDB.Transaction.first(schema, key))

  @doc """
  Insert missing records by a unique indexed field. The first occurrence wins.
  Existing records keep their identity and do not replay creation effects.
  """
  @spec ensure_all!(World.t(), atom(), [struct()], atom()) :: [struct()]
  def ensure_all!(world, type, records, unique) do
    binding = binding_for(World.definition!(world, type).module)
    schema = Keyword.fetch!(binding, :schema)
    keys = Enum.map(records, &Map.fetch!(&1, unique))
    if nil in keys, do: raise(ArgumentError, "missing unique field")

    case Objects.indexed_many(world.db, schema, unique, keys) do
      {:ok, rows} ->
        existing = Map.new(rows, fn {row, _} -> {Map.fetch!(row, unique), row} end)

        records
        |> Enum.uniq_by(&Map.fetch!(&1, unique))
        |> Enum.map(fn record ->
          Map.get_lazy(existing, Map.fetch!(record, unique), fn ->
            insert!(world, type, record).record
          end)
        end)

      {:error, reason} ->
        EntiaDB.Transaction.rollback(reason)
    end
  end

  @doc "Address of the actor bound to a record."
  @spec address(struct()) :: Actor.address()
  def address(%schema{} = row),
    do: {schema.__actor__().type, address(binding_for(schema), Objects.key(row))}

  @doc false
  def address(nil, id), do: id

  def address(binding, id) do
    case Keyword.get(binding, :prefix, "") do
      "" -> id
      prefix -> prefix <> to_string(id)
    end
  end

  @doc false
  # The database object behind an address, without reading it.
  def object(binding, id) do
    prefix = Keyword.get(binding, :prefix, "")

    with {:ok, key} <- key(id, prefix, byte_size(prefix)),
         do: {:ok, Objects.identity({Keyword.fetch!(binding, :schema), key})}
  end

  @doc false
  def fetch(world, type, id, binding) do
    schema = Keyword.fetch!(binding, :schema)
    prefix = Keyword.get(binding, :prefix, "")
    size = byte_size(prefix)

    with {:ok, key} <- key(id, prefix, size),
         {:ok, [{row, revision}]} <- Objects.read(world.db, schema, [key]) do
      load(world, type, id, row, revision, binding)
    else
      {:ok, [nil]} -> {:error, :not_found}
      error -> error
    end
  end

  @doc false
  def find(world, type, binding, filters, limit) do
    schema = Keyword.fetch!(binding, :schema)
    aliases = Keyword.get(binding, :aliases, [])

    with true <- Keyword.keyword?(filters),
         index = for({k, v} <- filters, do: {Keyword.get(aliases, k, k), v}),
         true <- Enum.all?(Keyword.keys(index), &(&1 in schema.__schema__(:fields))),
         {:ok, rows} <- select(world.db, schema, index, limit) do
      load_many(world, type, binding, rows, limit)
    else
      false -> {:error, :invalid_index}
      error -> error
    end
  end

  defp select(db, schema, [], :all), do: Objects.records(db, schema)
  defp select(db, schema, [], limit), do: Objects.scan(db, schema, limit)

  defp select(db, schema, [{field, value}] = index, _) do
    cond do
      value == [] ->
        {:ok, []}

      schema.__schema__(:primary_key) == [field] ->
        with {:ok, rows} <- Objects.read(db, schema, Enum.uniq(List.wrap(value))),
             do: {:ok, Enum.reject(rows, &is_nil/1)}

      is_list(value) ->
        Objects.indexed_many(db, schema, field, value)

      true ->
        Objects.indexed(db, schema, index)
    end
  end

  defp select(db, schema, index, _), do: Objects.indexed(db, schema, index)

  defp load_many(world, type, binding, rows, limit) do
    rows
    |> Enum.reduce_while({0, []}, fn {row, revision}, acc ->
      id = address(binding, Objects.key(row))
      collect(load(world, type, id, row, revision, binding), acc, limit)
    end)
    |> case do
      {:error, _} = error -> error
      {_, actors} -> {:ok, Enum.reverse(actors)}
    end
  end

  defp collect({:ok, actor}, {count, acc}, limit) when count + 1 == limit,
    do: {:halt, {limit, [actor | acc]}}

  defp collect({:ok, actor}, {count, acc}, _), do: {:cont, {count + 1, [actor | acc]}}
  defp collect({:error, :not_found}, acc, _), do: {:cont, acc}
  defp collect(error, _, _), do: {:halt, error}

  defp key(id, "", _), do: {:ok, id}

  defp key(id, prefix, size) do
    case id do
      <<^prefix::binary-size(^size), key::binary>> when key != "" -> {:ok, key}
      _ -> {:error, :not_found}
    end
  end

  @doc false
  def load(world, type, id, row, revision, binding) do
    spec = World.definition!(world, type)

    actor = %Actor{
      world: world,
      type: type,
      id: id,
      version: spec.version,
      revision: revision,
      record: row,
      mission: if(key = binding[:mission], do: Map.fetch!(row, key))
    }

    result =
      if adapter = binding[:adapter] do
        adapter.load_record(world, spec.module, row, revision)
      else
        with {:ok, state} <- fields(spec, binding, row), do: {:ok, state, nil}
      end

    with {:ok, state, data} <- result,
         :ok <- Definition.validate(spec.fields, state),
         do: {:ok, %{actor | state: state, data: data}}
  end

  defp fields(spec, binding, row) do
    keys = Map.keys(spec.fields) -- Keyword.get(binding, :except, [])
    aliases = Keyword.get(binding, :aliases, [])

    initial =
      if variant = binding[:variant] do
        key = apply(spec.module, variant, [row])
        if key, do: %{variant: key}, else: %{}
      else
        %{}
      end

    with {:ok, defaults} <- Definition.initial(spec, initial) do
      state =
        for name <- keys,
            {:ok, value} <- [Map.fetch(row, Keyword.get(aliases, name, name))],
            into: defaults,
            do: {name, value}

      {:ok, state}
    end
  end

  @doc false
  def stage(%{record: %schema{} = row} = actor, ctx, opts) do
    # Some callbacks (in particular :info) prepare outside the commit. Fence
    # their updates to the same revision even when the record was not read here.
    # A record created in this transaction has no revision to fence.
    if actor.revision && (ctx.changes != %{} or ctx.mission != actor.mission or ctx.outbox != []) do
      EntiaDB.Transaction.remember(schema, Objects.key(row), actor.revision, row)
    end

    binding = binding_for(Actor.definition(actor).module)

    if adapter = binding[:adapter],
      do: adapter.stage_record(actor, ctx, opts),
      else: write(actor, ctx, opts, binding)
  end

  defp write(actor, ctx, opts, binding) do
    changed = Map.keys(ctx.changes)

    cond do
      not is_nil(ctx.removal) ->
        {:error, :record_removal_unsupported}

      Enum.any?(changed, &immutable?(&1, binding)) ->
        {:error, :immutable_record_field}

      actor.mission !== ctx.mission and is_nil(binding[:mission]) ->
        {:error, :missing_mission_field}

      changed == [] and actor.mission === ctx.mission ->
        {:ok, ctx}

      true ->
        options = Keyword.merge(binding, Keyword.take(opts, [:changeset]))

        with {:ok, row} <- Objects.stage(actor.record, columns(actor, ctx, binding), options),
             do: {:ok, %{ctx | record: row}}
    end
  end

  defp immutable?(name, binding) do
    name in Keyword.get(binding, :except, []) or
      (Keyword.has_key?(Keyword.get(binding, :aliases, []), name) and
         name not in Keyword.get(binding, :movable, []))
  end

  defp columns(actor, ctx, binding) do
    aliases = Keyword.get(binding, :aliases, [])

    changes =
      Map.new(ctx.changes, fn {name, value} -> {Keyword.get(aliases, name, name), value} end)

    if actor.mission === ctx.mission,
      do: changes,
      else: Map.put(changes, binding[:mission], ctx.mission)
  end
end
