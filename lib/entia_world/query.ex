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

      Enum.reduce_while(types, {:ok, []}, fn type, {:ok, acc} ->
        with {:ok, rows, _} <- DB.scan(world.db, type, limit - length(acc)),
             {:ok, values} <- load_rows(world, type, rows) do
          result = acc ++ values
          if length(result) == limit, do: {:halt, {:ok, result}}, else: {:cont, {:ok, result}}
        else
          error -> {:halt, error}
        end
      end)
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
    group = {:group, Store.group(actor.type, type), actor.id}
    select(actor.world, [group], Keyword.delete(opts, :type), nil, fn _ -> true end)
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
    fields = Keyword.get(opts, :fields, [:x, :y])
    policy = World.definition(world).visibility

    with {:ok, address} <- observer(world, opts[:as]),
         {:ok, viewer} <- viewer(world, address, policy),
         %{x: x, y: y} <- viewer.state do
      # Policies can depend on private, authoritative state. Never make an
      # authorization decision from a potentially delayed display projection.
      view = if is_nil(policy) and !opts[:fresh], do: projection(world, fields)
      visible? = fn actor -> is_nil(policy) or policy.visible?(viewer, actor) end

      with {:ok, actors} <- around(world, {x, y}, opts, view, visible?) do
        {:ok, Enum.map(actors, &project(&1, fields))}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :no_position}
    end
  end

  defp viewer(world, {type, id}, nil) do
    with :ok <- known_type(world, type),
         {:ok, fields} <- DB.get(world.db, DB.object(type, id), fields: [:x, :y]) do
      {:ok, %{state: Store.project(fields, [:x, :y])}}
    else
      {:error, %DB.Error{code: :not_found}} -> {:error, :not_found}
      error -> error
    end
  end

  defp viewer(world, address, _policy), do: World.get(world, address)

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

    Enum.reduce_while(sources, {:ok, []}, fn {type, emitter}, {:ok, acc} ->
      opts = [type: type, radius: emitter.bound, limit: @max_results]

      relevant? = fn source ->
        r = radius(emitter.radius, source)

        Actor.address(source) != Actor.address(target) and is_number(r) and r >= 0 and
          distance2(source.state, {x, y}) <= r * r
      end

      case around(target.world, {x, y}, opts, nil, relevant?) do
        {:ok, actors} ->
          effects =
            for source <- actors do
              opts = Keyword.replace!(emitter.options, :radius, radius(emitter.radius, source))

              %{
                name: emitter.name,
                source: Actor.address(source),
                priority: emitter.priority,
                modifiers: emitter.modifiers,
                options: opts
              }
            end

          {:cont, {:ok, effects ++ acc}}

        error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, effects} -> {:ok, Enum.sort_by(effects, &{&1.priority, &1.source, &1.name})}
      error -> error
    end
  end

  defp influences(_), do: {:error, :no_position}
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

  defp observer(world, %Actor{world: world} = actor), do: {:ok, Actor.address(actor)}

  defp observer(_, {type, _} = address) when is_atom(type) and not is_nil(type),
    do: {:ok, address}

  defp observer(_, _), do: {:error, :invalid_observer}

  defp public_fields(spec, fields) do
    for {name, {_, opts}} <- spec.fields,
        name in fields and Keyword.get(opts, :public, true),
        do: name
  end

  defp project(actor, fields) do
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

  defp known_type(_, nil), do: :ok

  defp known_type(world, type) do
    if Map.has_key?(World.definition(world).actors, type), do: :ok, else: {:error, :unknown_actor}
  end

  defp select(world, cells, opts, view, predicate) do
    type = opts[:type]

    with {:ok, limit} <- limit(opts), :ok <- known_type(world, type) do
      types = Map.new(matching_types(world, opts), &{to_string(&1), &1})

      Enum.reduce_while(cells, {:ok, %{}}, fn cell, {:ok, acc} ->
        selector = if type, do: Grid.of_type(cell, type), else: cell

        with {:ok, ids} <- DB.members(world.db, selector),
             ids =
               if(opts[:trait],
                 do: Enum.filter(ids, &Map.has_key?(types, elem(&1, 1))),
                 else: ids
               ),
             cache = if(view && ids != [], do: Cells.get(world, cell)),
             {:ok, found} <- batches({world, cache}, ids, types, predicate, acc, limit) do
          if map_size(found) == limit, do: {:halt, {:ok, found}}, else: {:cont, {:ok, found}}
        else
          error -> {:halt, error}
        end
      end)
      |> case do
        {:ok, actors} -> {:ok, Map.values(actors)}
        error -> error
      end
    end
  end

  defp batches(_, [], _, _, acc, _), do: {:ok, acc}
  defp batches(_, _, _, _, acc, limit) when map_size(acc) >= limit, do: {:ok, acc}

  defp batches(source, ids, types, predicate, acc, limit) do
    {batch, rest} = Enum.split(ids, min(limit - map_size(acc), 128))

    with {:ok, rows, _} <- fetch(source, batch) do
      Enum.zip(batch, rows)
      |> Enum.reduce_while({:ok, acc}, fn
        {_, nil}, current ->
          {:cont, current}

        {{:object, type, id} = key, row}, {:ok, acc} = current ->
          case load(elem(source, 0), types[type], id, row) do
            {:ok, actor} ->
              if predicate.(actor),
                do: {:cont, {:ok, Map.put(acc, key, actor)}},
                else: {:cont, current}

            error ->
              {:halt, error}
          end
      end)
      |> case do
        {:ok, acc} -> batches(source, rest, types, predicate, acc, limit)
        error -> error
      end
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
