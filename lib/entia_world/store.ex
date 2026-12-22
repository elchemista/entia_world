defmodule EntiaWorld.Store do
  @moduledoc false
  alias EntiaDB, as: DB
  alias EntiaDB.Transaction
  alias EntiaWorld.{Actor, Record, World}

  def prepare(module) do
    definition = module.__world__()
    actors = Map.new(definition.actors, fn {type, mod} -> {type, mod.__actor__()} end)
    schema = %{definition | actors: actors}

    for {_, actor} <- actors do
      for {_, mission} <- actor.missions, do: Code.ensure_loaded!(mission)
      for {law, _} <- actor.laws, do: Code.ensure_loaded!(law)
    end

    for {law, _} <- schema.laws, do: Code.ensure_loaded!(law)
    for {_, profile} <- schema.rulesets, {law, _} <- profile.laws, do: Code.ensure_loaded!(law)
    schema
  end

  def configure(db, module, id, opts) do
    schema = prepare(module)
    metadata = DB.object(:ew_world, id)

    with :ok <- persistent({schema, opts}),
         {:ok, catalog} <- EntiaWorld.Catalog.open(schema),
         {:ok, [row], _} <- DB.fetch(db, [metadata]),
         {:ok, settings} <- settings(row, schema, id, opts),
         :ok <- check_ruleset(schema, settings.ruleset),
         {:ok, _, _} <- DB.execute(db, declarations(schema, settings.persistence)),
         :ok <- EntiaWorld.Deadlines.prepare(db, schema.actors, row),
         {:ok, selector} <- DB.world(db, :ew_scene, id),
         fields = %{schema: DB.etf(schema), settings: DB.etf(settings), deadline_index: true},
         {:ok, _} <- DB.write(db, [{:put, metadata, fields}]) do
      {:ok,
       %World{
         db: db,
         catalog: catalog,
         id: id,
         module: module,
         selector: selector,
         name: settings.name,
         ruleset: settings.ruleset,
         seed: settings.seed
       }}
    end
  end

  defp check_ruleset(_, nil), do: :ok

  defp check_ruleset(schema, key) do
    if Map.has_key?(schema.rulesets, key), do: :ok, else: {:error, :unknown_ruleset}
  end

  defp settings(nil, _, id, opts) do
    settings = %{
      name: Keyword.get(opts, :name, to_string(id)),
      ruleset: opts[:ruleset],
      seed: Keyword.get(opts, :seed, 0),
      persistence: Keyword.get(opts, :persistence, :durable)
    }

    case settings.persistence do
      :durable -> {:ok, settings}
      {:buffered, ms} when is_integer(ms) and ms > 0 -> {:ok, settings}
      _ -> {:error, :invalid_persistence}
    end
  end

  defp settings({_, _, fields}, schema, _, opts) do
    stored = decode(fields["schema"])
    settings = Map.put_new(decode(fields["settings"]), :ruleset, nil)

    cond do
      Enum.any?(settings, fn {k, v} -> Keyword.get(opts, k, v) != v end) ->
        {:error, :world_options_mismatch}

      stored.version > schema.version ->
        {:error, :world_downgrade}

      settings.ruleset && stored.rulesets[settings.ruleset] != schema.rulesets[settings.ruleset] &&
          stored.version == schema.version ->
        {:error, :ruleset_changed}

      stored.cell_size != schema.cell_size ->
        {:error, :grid_changed}

      removed_keys?(Map.get(stored, :items, %{}), schema.items) ->
        {:error, :missing_item}

      true ->
        Enum.find_value(stored.actors, {:ok, settings}, fn {type, old} ->
          schema_error(type, old, schema.actors[type])
        end)
    end
  end

  defp removed_keys?(old, new), do: Enum.any?(Map.keys(old), &(not Map.has_key?(new, &1)))

  defp schema_error(type, _, nil), do: {:error, {:missing_actor, type}}

  defp schema_error(type, old, new) do
    cond do
      removed_keys?(Map.get(old, :variants, %{}), new.variants) ->
        {:error, {:missing_variant, type}}

      new.version < old.version ->
        {:error, {:actor_downgrade, type}}

      new.version > old.version and not function_exported?(new.module, :migrate, 2) ->
        {:error, {:missing_migration, type}}

      new.version == old.version and new.fields != old.fields ->
        {:error, {:schema_changed, type}}

      true ->
        nil
    end
  end

  defp declarations(schema, persistence) do
    {bound, native} =
      Enum.split_with(schema.actors, fn {_, spec} -> Record.binding_for(spec.module) end)

    types = Enum.sort(for {type, _} <- native, do: type)
    grid = if schema.cell_size, do: " SPATIAL USING x,y CELL #{schema.cell_size}", else: ""

    policy =
      case persistence do
        :durable -> "DURABLE"
        {:buffered, ms} -> "BUFFERED #{ms} MS"
      end

    # A mapped record retains its own persistence, ownership and indexes.
    # An empty world still needs a selector for subscriptions.
    sources = if types == [], do: ["ew_empty"], else: types

    world =
      "DEFINE WORLD ew_scene BY world_id FOR #{Enum.join(sources, ",")}#{grid} PERSIST #{policy} END"

    mailboxes = for {type, _} <- bound, do: "DEFINE ACTOR #{type} MAILBOX #{policy} END"

    # Native event lifetimes also make deletion cancel mail, revoke leases and
    # reject sends to missing actors. Only the engine uses the reserved prefix.
    actors =
      for type <- types do
        ~s(DEFINE ACTOR #{type} STATE #{type} EPHEMERAL UNTIL EVENT "ew_remove_#{type}" BY key END)
      end

    groups =
      for {type, actor} <- native, {:belongs_to, parent} <- actor.relations do
        "DEFINE GROUP #{group(parent, type)} BY #{parent}_id FOR #{type}"
      end

    Enum.join([world] ++ groups ++ actors ++ mailboxes, "\n")
  end

  def group(parent, child), do: "ew_rel_#{byte_size(to_string(parent))}_#{parent}_#{child}"

  def identity(%{record: %{} = _row} = actor), do: Record.identity(actor)
  def identity(actor), do: DB.object(actor.type, actor.id)

  # A mapped actor lives in its record, not in an object named after its type.
  def object(world, {type, id}) do
    case Record.binding_for(World.definition!(world, type).module) do
      nil -> {:ok, DB.object(type, id)}
      binding -> Record.object(binding, id)
    end
  end

  def fetch(world, type, id) do
    case Record.binding_for(World.definition!(world, type).module) do
      nil -> fetch_native(world, type, id)
      binding -> Record.fetch(world, type, id, binding)
    end
  end

  defp fetch_native(world, type, id) do
    with {:ok, [row], _} <- DB.fetch(world.db, [DB.object(type, id)]) do
      if row, do: load(world, type, row), else: {:error, :not_found}
    end
  end

  def load(world, type, {id, rev, fields}) do
    spec = World.definition!(world, type)
    version = fields["ew_version"]

    state =
      for {k, v} <- Map.drop(fields, ["ew_version", "ew_mission", "world_id"]), into: %{} do
        {String.to_existing_atom(k), scalar(v)}
      end

    state = if version < spec.version, do: spec.module.migrate(version, state), else: state
    state = Map.merge(Map.new(spec.fields, fn {key, _} -> {key, nil} end), state)

    with :ok <- EntiaWorld.Definition.validate(spec.fields, state) do
      {:ok,
       %Actor{
         world: world,
         id: id,
         type: type,
         version: spec.version,
         migrated: version < spec.version,
         revision: rev,
         state: state,
         mission: decode(fields["ew_mission"])
       }}
    end
  end

  def project(fields, names) do
    for name <- names,
        {:ok, v} <- [Map.fetch(fields, to_string(name))],
        into: %{},
        do: {name, scalar(v)}
  end

  defp scalar(<<131, _::binary>> = data), do: decode(data)
  defp scalar(value), do: value
  defp decode(nil), do: nil
  defp decode(value), do: :erlang.binary_to_term(value, [:safe])

  defp encode(v) when is_number(v) or is_binary(v) or is_boolean(v) or is_nil(v), do: v
  defp encode(v), do: DB.etf(v)

  defp persistent(value), do: if(data?(value), do: :ok, else: {:error, :non_persistent_data})

  def data?(v) when is_map(v), do: Enum.all?(Map.to_list(v), &data?/1)
  def data?(v) when is_list(v), do: Enum.all?(v, &data?/1)
  def data?(v) when is_tuple(v), do: data?(Tuple.to_list(v))
  def data?(v), do: is_number(v) or is_atom(v) or is_binary(v)

  def commit(actor, ctx, authority, message) do
    World.transaction(
      actor.world,
      fn ->
        if match?(%DB.Lease{}, authority), do: Transaction.authorize(authority)
        if message, do: Transaction.stage({:ack, message})

        case stage(actor, ctx, []) do
          {:ok, _} -> :committed
          {:error, reason} -> Transaction.rollback(reason)
        end
      end,
      return: :revision,
      retries: 0
    )
  end

  # Records and native objects share the same validation, outbox, lease
  # fencing and notification boundary, even when they target one another.
  def stage(actor, ctx, opts) do
    with {:ok, next} <- persist(actor, ctx, opts) do
      for check <- target_check(ctx.target, identity(actor)), do: Transaction.stage(check)

      Enum.each(Enum.reverse(next.outbox), &post(&1, actor))

      for op <- history(actor, ctx), do: Transaction.stage(op)

      if Enum.any?(next.outbox, &match?({:emit, _, _}, &1)) do
        EntiaWorld.Action.react(actor, next)
        notify_later(actor, next)
      end

      {:ok, next}
    end
  end

  defp post({:deadline, record}, actor), do: EntiaWorld.Deadlines.put(actor.world, [record])
  defp post(op, actor), do: Transaction.stage(operation(op, Actor.address(actor)))

  defp notify_later(actor, ctx),
    do: Transaction.after_commit(&EntiaWorld.Subscriber.notify(actor, ctx, &1))

  defp persist(%{record: %{} = _row} = actor, ctx, opts), do: Record.stage(actor, ctx, opts)

  defp persist(actor, ctx, _) do
    object = identity(actor)

    if Record.binding_for(Actor.definition(actor).module) do
      if map_size(ctx.changes) == 0 and is_nil(ctx.removal) and ctx.mission == actor.mission,
        do: {:ok, ctx},
        else: {:error, :not_found}
    else
      persist_native(actor, ctx, object)
    end
  end

  defp persist_native(actor, ctx, object) do
    with :ok <- Transaction.reserve(object) do
      Transaction.stage({:expect, object, actor.revision})
      Enum.each(changes(actor, ctx, object), &Transaction.stage/1)
      {:ok, ctx}
    end
  end

  defp history(_, %{scene: nil}), do: []

  defp history(actor, ctx) do
    art = World.presentation(actor.world, actor.type, ctx.state[:variant])
    scene = %{at: ctx.now, art: art, actor: EntiaWorld.Query.project(ctx, ctx.scene)}
    [{:append, :ew_scene_history, %{scene: DB.etf(scene)}}]
  end

  def scene(world, revision) do
    case DB.get(world.db, DB.object(:ew_scene_history, revision)) do
      {:ok, %{"scene" => data}} -> {:ok, decode(data)}
      {:error, %DB.Error{code: :not_found}} -> {:error, :not_found}
      error -> error
    end
  end

  # The actor that was checked must still be at the observed revision on commit.
  defp target_check(nil, _), do: []

  defp target_check(target, object) do
    key = identity(target)
    if key == object, do: [], else: [{:expect, key, target.revision}]
  end

  defp gone(actor), do: tombstone(Actor.address(actor))
  def tombstone({type, id}), do: DB.object("ew_gone_#{type}", id)

  @doc "Build an EntiaDB write for a replaceable, passive spatial projection."
  def projection(world, {type, id}, attrs) do
    spec = World.definition!(world, type)

    unless spec.mode == :passive and is_nil(Record.binding_for(spec.module)),
      do: raise(ArgumentError, "projection requires a passive native type")

    :ok = World.permitted?(world, type)
    {:ok, state} = EntiaWorld.Definition.initial(spec, attrs)
    :ok = EntiaWorld.Definition.validate(spec.fields, state)
    :ok = persistent(state)
    {:put, DB.object(type, id), snapshot(state, world.id, spec.version)}
  end

  defp snapshot(state, world_id, version) do
    # Empty fields take no room.
    fields = for {name, value} <- state, not is_nil(value), into: %{}, do: {name, encode(value)}
    Map.merge(fields, %{world_id: world_id, ew_version: version})
  end

  defp changes(actor, %{removal: reason} = ctx, object) when not is_nil(reason) do
    EntiaWorld.Deadlines.cancel_for(actor.world, Actor.address(actor))
    [{:delete, object}, {:put, gone(actor), %{at: ctx.now, reason: DB.etf(reason)}}]
  end

  defp changes(actor, ctx, object) do
    # Replace on creation, migration or field deletion. Patch ordinary updates
    # so unchanged inventories and histories never cross the NIF boundary again.
    replace =
      is_nil(actor.revision) or actor.migrated or
        Enum.any?(actor.state, fn {key, _} -> not Map.has_key?(ctx.state, key) end)

    if replace do
      fields = snapshot(ctx.state, actor.world.id, actor.version)
      fields = if ctx.mission, do: Map.put(fields, :ew_mission, DB.etf(ctx.mission)), else: fields
      checks = if is_nil(actor.revision), do: [{:expect, gone(actor), nil}], else: []
      checks ++ [{:put, object, fields}]
    else
      fields = Map.new(ctx.changes, fn {name, value} -> {name, encode(value)} end)

      fields =
        if ctx.mission === actor.mission,
          do: fields,
          else: Map.put(fields, :ew_mission, encode(ctx.mission))

      if map_size(fields) == 0, do: [], else: [{:patch, object, fields}]
    end
  end

  defp operation({:emit, name, fields}, _) do
    {:emit, name, Map.new(fields, fn {key, value} -> {key, encode(value)} end)}
  end

  defp operation({kind, {type, id}, name, payload, opts}, from) do
    {:send, {:actor, type, id}, :ew_work, %{data: DB.etf({kind, name, payload, from})}, opts}
  end

  def validate_outbox(world, ops) do
    Enum.find_value(ops, :ok, &delivery_error(world, &1))
  end

  defp delivery_error(_, {:emit, name, _}) do
    if String.starts_with?(to_string(name), "ew_"), do: {:error, :reserved_event}
  end

  defp delivery_error(world, {:deadline, %schema{} = record}) do
    {type, id} = schema.address(record)
    delivery_error(world, {:message, {type, id}, :deadline, %{}, []})
  end

  defp delivery_error(world, {_, {type, _}, _, _, _}) do
    case World.definition(world).actors[type] do
      nil -> {:error, :unknown_actor}
      mod -> if mod.__actor__().mode == :passive, do: {:error, :passive}
    end
  end

  def enqueue(actor, kind, name, payload, opts) do
    op = {kind, Actor.address(actor), name, payload, opts}

    with :ok <- validate_outbox(actor.world, [op]), true <- data?(op) do
      db = actor.world.db

      case Transaction.database() do
        nil ->
          DB.write(db, [operation(op, nil)])

        ^db ->
          :ok = Transaction.stage(operation(op, nil))
          {:ok, :staged}

        _ ->
          {:error, :wrong_database}
      end
    else
      false -> {:error, :non_persistent_data}
      error -> error
    end
  end

  def unpack(%{name: "ew_work", payload: %{"data" => data}}), do: decode(data)
  def unpack(msg), do: {:message, msg.name, msg.payload, nil}

  def reject(message, reason) do
    {:actor, family, id} = message.lease.object

    DB.write(message.lease, [
      {:ack, message},
      {:append, :ew_failure,
       %{
         message_id: message.id,
         family: to_string(family),
         actor_id: id,
         work: DB.etf(unpack(message)),
         reason: inspect(reason)
       }}
    ])
  end
end
