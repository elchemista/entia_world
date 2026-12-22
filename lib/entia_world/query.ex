defmodule EntiaWorld.Query do
  @moduledoc false
  alias EntiaDB, as: DB
  alias EntiaDB.World, as: Grid
  alias EntiaWorld.{Actor, Cells, Store, World}

  @max_cells 256
  @max_results 1_000

  # Each instance owns a namespace. A bounded type scan avoids materializing
  # all identities in the world just to return the first few actors.
  def find(world, opts) do
    with {:ok, limit} <- limit(opts),
         :ok <- known_type(world, opts[:type]) do
      types = matching_types(world, opts)

      if filters = opts[:where],
        do: find_indexed(world, types, filters, limit),
        else: Enum.reduce_while(types, {:ok, []}, &scan_type(world, &1, &2, limit))
    end
  end

  defp find_indexed(_, [], _, _), do: {:ok, []}

  defp find_indexed(world, [type], filters, limit) do
    case EntiaWorld.Record.binding_for(World.definition!(world, type).module) do
      nil -> {:error, :indexed_actor_required}
      binding -> EntiaWorld.Record.find(world, type, binding, filters, limit)
    end
  end

  defp find_indexed(_, _, _, _), do: {:error, :indexed_actor_required}

  defp scan_type(world, type, {:ok, acc}, limit) do
    case scan(world, type, limit - length(acc)) do
      {:ok, values} when length(acc) + length(values) == limit -> {:halt, {:ok, acc ++ values}}
      {:ok, values} -> {:cont, {:ok, acc ++ values}}
      error -> {:halt, error}
    end
  end

  defp scan(world, type, size) do
    case EntiaWorld.Record.binding_for(World.definition!(world, type).module) do
      nil ->
        with {:ok, rows, _} <- DB.scan(world.db, type, size), do: load_rows(world, type, rows)

      binding ->
        EntiaWorld.Record.find(world, type, binding, binding[:where] || [], size)
    end
  end

  defp load_rows(world, type, rows) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, acc} ->
      case Store.load(world, type, row) do
        {:ok, actor} -> {:cont, {:ok, [actor | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, result} -> {:ok, Enum.reverse(result)}
      error -> error
    end
  end

  def children(actor, type, opts) do
    child = World.definition!(actor.world, type)

    if EntiaWorld.Record.binding_for(child.module) do
      id = if actor.record, do: elem(Store.identity(actor), 2), else: actor.id
      field = EntiaWorld.Definition.reference(actor.type)
      find(actor.world, Keyword.merge(opts, type: type, where: [{field, id}]))
    else
      group = {:group, Store.group(actor.type, type), actor.id}
      select(actor.world, [group], Keyword.delete(opts, :type), nil, fn _ -> true end)
    end
  end

  def nearby(world, point, opts), do: around(world, point, opts, nil, fn _ -> true end)

  defp around(world, {x, y}, opts, view, visible?) do
    radius = opts[:radius]

    with true <- is_number(x) and is_number(y) and is_number(radius) and radius >= 0,
         {:ok, cells} <- Grid.cells(world.selector, x, y, radius, @max_cells) do
      select(world, cells, opts, view, fn actor ->
        distance2(actor.state, {x, y}) <= radius * radius and visible?.(actor)
      end)
    else
      false -> {:error, :invalid_radius}
      error -> error
    end
  end

  def observe(world, opts) do
    with {:ok, window} <- window(world, opts), do: rows(world, opts, window)
  end

  def window(world, opts) do
    spec = World.definition(world)
    policy = if spec.sensors == [], do: spec.visibility, else: :sensors

    with {:ok, address} <- observer(world, opts[:as]),
         {:ok, viewer} <- viewer(world, address, policy),
         %{x: x, y: y} when is_number(x) and is_number(y) <- viewer.state,
         {:ok, radius} <- observation_radius(spec.sensors, viewer, opts[:radius]),
         {:ok, cells} <- Grid.cells(world.selector, x, y, radius, @max_cells) do
      {:ok, %{viewer: viewer, point: {x, y}, radius: radius, cells: cells, address: address}}
    else
      {:error, _} = error -> error
      _ -> {:error, :no_position}
    end
  end

  def rows(world, opts, window) do
    fields = Keyword.get(opts, :fields, [:x, :y])
    policy = World.definition(world).visibility
    view = if is_nil(policy) and !opts[:fresh], do: projection(world, fields)

    visible = fn actor ->
      distance2(actor.state, window.point) <= window.radius * window.radius and
        (is_nil(policy) or policy.visible?(window.viewer, actor))
    end

    with {:ok, actors} <- select(world, window.cells, opts, view, visible) do
      {:ok, Enum.map(actors, &project(&1, fields))}
    end
  end

  def visible?(viewer, target) do
    spec = World.definition(viewer.world)

    (is_nil(spec.visibility) or spec.visibility.visible?(viewer, target)) and
      Enum.all?(spec.sensors, &in_range?(viewer, target, &1.radius(viewer)))
  end

  def in_range?(%{state: %{x: x, y: y}}, target, r)
      when is_number(x) and is_number(y) and is_number(r) and r >= 0,
      do: distance2(target.state, {x, y}) <= r * r

  def in_range?(_, _, _), do: false

  defp observation_radius(sensors, viewer, requested)
       when is_number(requested) and requested >= 0 do
    Enum.reduce_while(sensors, {:ok, requested}, fn sensor, {:ok, radius} ->
      case sensor.radius(viewer) do
        r when is_number(r) and r >= 0 -> {:cont, {:ok, min(radius, r)}}
        _ -> {:halt, {:error, :invalid_radius}}
      end
    end)
  end

  defp observation_radius(_, _, _), do: {:error, :invalid_radius}

  defp viewer(world, {type, id} = address, nil) do
    with :ok <- known_type(world, type) do
      if EntiaWorld.Record.binding_for(World.definition!(world, type).module) do
        World.get(world, address)
      else
        position(world, type, id)
      end
    end
  end

  defp viewer(world, address, _policy), do: World.get(world, address)

  defp position(world, type, id) do
    case DB.get(world.db, DB.object(type, id), fields: [:x, :y]) do
      {:ok, fields} -> {:ok, %{state: Store.project(fields, [:x, :y])}}
      {:error, %DB.Error{code: :not_found}} -> {:error, :not_found}
      error -> error
    end
  end

  defp projection(world, fields) do
    is_list(world.projection) and Enum.all?(fields, &(&1 in world.projection))
  end

  # During a transition, resolve effects against the proposed position, including
  # movement in this very command. Ordinary actor snapshots are refreshed first.
  def effects(%EntiaWorld.Transition{} = ctx), do: influences(ctx)

  def effects(actor) do
    with {:ok, current} <- Actor.reload(actor), do: influences(current)
  end

  defp influences(%{state: %{x: x, y: y}} = target) when is_number(x) and is_number(y) do
    reactions = Actor.definition(target).reactions

    sources =
      for {type, mod} <- World.definition(target.world).actors,
          emitter <- mod.__actor__().emits,
          emitter.targets == :all or target.type in emitter.targets,
          List.keymember?(reactions, emitter.name, 0),
          do: {type, emitter}

    sources
    |> Enum.reduce_while({:ok, []}, fn {type, emitter}, {:ok, acc} ->
      case sources_in_range(target, {x, y}, type, emitter) do
        {:ok, actors} -> {:cont, {:ok, Enum.map(actors, &effect(&1, emitter)) ++ acc}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, effects} -> {:ok, Enum.sort_by(effects, &{&1.priority, &1.source, &1.name})}
      error -> error
    end
  end

  defp influences(_), do: {:error, :no_position}

  defp sources_in_range(target, point, type, emitter) do
    opts = [type: type, radius: emitter.bound, limit: @max_results]

    around(target.world, point, opts, nil, fn source ->
      r = radius(emitter.radius, source)

      Actor.address(source) != Actor.address(target) and is_number(r) and r >= 0 and
        distance2(source.state, point) <= r * r
    end)
  end

  defp effect(source, emitter) do
    %{
      name: emitter.name,
      source: Actor.address(source),
      priority: emitter.priority,
      modifiers: emitter.modifiers,
      options: Keyword.replace!(emitter.options, :radius, radius(emitter.radius, source))
    }
  end

  defp radius(value, _) when is_number(value), do: value
  defp radius(key, source), do: Map.get(source.state, key)

  defp matching_types(world, opts) do
    case {opts[:type], opts[:trait]} do
      {nil, nil} -> Map.keys(World.definition(world).actors)
      {nil, trait} -> World.types_with(world, trait)
      {type, nil} -> [type]
      {type, trait} -> if trait in World.definition!(world, type).traits, do: [type], else: []
    end
  end

  def observer(world, %Actor{world: world} = actor), do: {:ok, Actor.address(actor)}

  def observer(_, {type, _} = address) when is_atom(type) and not is_nil(type),
    do: {:ok, address}

  def observer(_, _), do: {:error, :invalid_observer}

  defp public_fields(spec, fields) do
    for {name, {_, opts}} <- spec.fields,
        name in fields and Keyword.get(opts, :public, true),
        do: name
  end

  def project(actor, fields) do
    public = public_fields(Actor.definition(actor), fields)
    Map.merge(Map.take(actor.state, public), %{type: actor.type, id: actor.id})
  end

  defp distance2(%{x: x, y: y}, {cx, cy}) when is_number(x) and is_number(y),
    do: (x - cx) * (x - cx) + (y - cy) * (y - cy)

  defp distance2(_, _), do: :infinity

  defp limit(opts) do
    case Keyword.get(opts, :limit, 100) do
      n when is_integer(n) and n in 1..@max_results -> {:ok, n}
      _ -> {:error, :invalid_limit}
    end
  end

  def known_type(_, nil), do: :ok

  def known_type(world, type) do
    if Map.has_key?(World.definition(world).actors, type), do: :ok, else: {:error, :unknown_actor}
  end

  defp select(world, cells, opts, view, predicate) do
    type = opts[:type]

    with {:ok, limit} <- limit(opts), :ok <- known_type(world, type) do
      types = Map.new(matching_types(world, opts), &{to_string(&1), &1})

      query = %{
        world: world,
        view: view,
        types: types,
        trait: opts[:trait],
        predicate: predicate,
        limit: limit
      }

      cells
      |> Enum.reduce_while({:ok, %{}}, fn cell, {:ok, acc} ->
        select_cell(query, cell, type, acc)
      end)
      |> case do
        {:ok, actors} -> {:ok, Map.values(actors)}
        error -> error
      end
    end
  end

  defp select_cell(query, cell, type, acc) do
    selector = if type, do: Grid.of_type(cell, type), else: cell

    with {:ok, ids} <- DB.members(query.world.db, selector),
         ids = filter_trait(query, ids),
         cache = if(query.view && ids != [], do: Cells.get(query.world, cell)),
         {:ok, found} <- batches(query, ids, cache, acc) do
      if map_size(found) == query.limit, do: {:halt, {:ok, found}}, else: {:cont, {:ok, found}}
    else
      error -> {:halt, error}
    end
  end

  defp filter_trait(%{trait: nil}, ids), do: ids
  defp filter_trait(query, ids), do: Enum.filter(ids, &Map.has_key?(query.types, elem(&1, 1)))

  defp batches(_, [], _, acc), do: {:ok, acc}
  defp batches(%{limit: limit}, _, _, acc) when map_size(acc) >= limit, do: {:ok, acc}

  defp batches(query, ids, cache, acc) do
    {batch, rest} = Enum.split(ids, min(query.limit - map_size(acc), 128))

    with {:ok, rows, _} <- fetch({query.world, cache}, batch),
         {:ok, acc} <-
           Enum.zip(batch, rows) |> Enum.reduce_while({:ok, acc}, &collect(&1, &2, query)) do
      batches(query, rest, cache, acc)
    end
  end

  defp collect({_, nil}, current, _), do: {:cont, current}

  defp collect({{:object, type, id} = key, row}, {:ok, acc} = current, query) do
    case load(query.world, query.types[type], id, row) do
      {:ok, actor} ->
        if query.predicate.(actor),
          do: {:cont, {:ok, Map.put(acc, key, actor)}},
          else: {:cont, current}

      error ->
        {:halt, error}
    end
  end

  defp fetch({world, nil}, ids), do: DB.fetch(world.db, ids)
  # Cold pages load asynchronously. A concurrent eviction or a pending move
  # must never turn a known member into a missing actor.
  defp fetch({world, view}, ids) do
    case DB.Cache.get_many(view, ids) do
      {:ok, rows, _} = result ->
        if Enum.any?(rows, &is_nil/1), do: DB.fetch(world.db, ids), else: result

      {:error, _} ->
        DB.fetch(world.db, ids)
    end
  end

  defp load(world, type, _, row) when is_tuple(row), do: Store.load(world, type, row)

  defp load(world, type, id, fields) do
    {:ok,
     %Actor{world: world, type: type, id: id, state: Store.project(fields, world.projection)}}
  end
end
