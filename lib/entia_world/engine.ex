defmodule EntiaWorld.Engine do
  @moduledoc false
  alias EntiaWorld.{Actor, Definition, Store, Transition, World}

  def create(world, type, id, attrs) do
    spec = World.definition!(world, type)

    with nil <- EntiaWorld.Record.binding_for(spec.module),
         {:ok, state} <- Definition.initial(spec, attrs),
         actor = %Actor{world: world, type: type, id: id, version: spec.version, state: state},
         {:ok, ctx} <- prepare(actor, {:create, :create, attrs, nil}, nil),
         {:ok, rev} <- Store.commit(actor, ctx, world.db, nil) do
      revision = if rev != :staged, do: rev
      {:ok, %{actor | revision: revision, state: ctx.state, mission: ctx.mission}}
    else
      binding when is_list(binding) -> {:error, :record_required}
      {:error, %EntiaDB.Error{code: :revision_conflict}} -> {:error, :already_exists_or_removed}
      error -> error
    end
  end

  @doc "Evaluate a detached scenario without reading or persisting an actor."
  @spec preview(World.t(), Actor.address(), map(), tuple(), keyword()) ::
          EntiaWorld.result(Transition.t())
  def preview(world, {type, id}, attrs, request, opts \\ []) do
    spec = World.definition!(world, type)

    with {:ok, state} <- Definition.initial(spec, attrs) do
      actor = %Actor{
        world: world,
        type: type,
        id: id,
        version: spec.version,
        state: state,
        revision: opts[:revision],
        mission: opts[:mission]
      }

      prepare(actor, request, opts[:local], opts[:now])
    end
  end

  def authorize(actor, name, as) do
    module = Actor.definition(actor).module
    if function_exported?(module, :authorize, 3), do: module.authorize(name, as, actor), else: :ok
  end

  def run(actor, request, authority, message, local, retries \\ 2) do
    case prepare(actor, request, local) do
      {:ok, ctx} ->
        case Store.commit(actor, ctx, authority, message) do
          {:ok, _rev} ->
            {:ok, ctx}

          {:error, %EntiaDB.Error{code: :revision_conflict}} when retries > 0 ->
            retry(actor, request, authority, message, local, retries)

          {:error, %EntiaDB.Error{code: :not_found}} when not is_nil(message) ->
            reject(message, :destination_removed)

          error ->
            error
        end

      {:error, reason} when not is_nil(message) ->
        reject(message, reason)

      error ->
        error
    end
  end

  defp retry(actor, request, authority, message, local, retries) do
    with {:ok, current} <- Actor.reload(actor) do
      run(current, request, authority, message, local, retries - 1)
    end
  end

  defp reject(message, reason) do
    with {:ok, _} <- Store.reject(message, reason), do: {:rejected, reason}
  end

  def response({:ok, %{reply: :ok}}), do: :ok
  def response({:ok, ctx}), do: {:ok, ctx.reply}
  def response(error), do: error

  def context(actor, local, now \\ nil) do
    %Transition{
      world: actor.world,
      type: actor.type,
      id: actor.id,
      revision: actor.revision,
      state: actor.state,
      record: actor.record,
      before: actor.state,
      mission: actor.mission,
      local: local,
      now: now || System.system_time(:millisecond)
    }
  end

  def prepare(actor, {kind, name, payload, from}, local, now \\ nil) do
    spec = Actor.definition(actor)
    ctx = %{context(actor, local, now) | kind: kind, name: name, from: from}

    laws = spec.laws ++ World.laws(actor.world)

    with :ok <- permitted(actor, ctx),
         {:ok, ctx} <- EntiaWorld.Interaction.prepare(actor, ctx, payload, spec.interactions),
         {:ok, proposal} <- Transition.normalize(dispatch(spec, ctx, payload)),
         {:ok, proposal} <- transform(laws, proposal),
         {:ok, proposal} <- removal(spec.module, proposal),
         proposal = %{proposal | changes: changed_fields(actor, proposal.state)},
         :ok <- validate(spec, actor.world, proposal, laws) do
      {:ok, proposal}
    end
  end

  defp permitted(actor, %{kind: kind, name: name, from: as})
       when kind in [:command, :start, :remove],
       do: if(EntiaWorld.Action.trusted?(as), do: :ok, else: authorize(actor, name, as))

  defp permitted(_, _), do: :ok

  defp dispatch(spec, %{kind: :command} = ctx, params) do
    case spec.commands[ctx.name] do
      nil ->
        {:error, :unknown_command}

      {module, fun, opts} ->
        fields = opts[:params]
        fields = if ctx.target && fields, do: Keyword.put(fields, :target, :address), else: fields

        with :ok <- Definition.validate_params(fields, params) do
          apply(module, fun, [
            ctx.name,
            params,
            %{ctx | opts: Map.get(spec.abilities, module, [])}
          ])
        end
    end
  end

  defp dispatch(spec, %{kind: :start, mission: nil} = ctx, params) do
    case spec.missions[ctx.name] do
      nil ->
        {:error, :unknown_mission}

      mod ->
        mission = %{name: ctx.name, phase: nil, data: %{}, due: nil, token: nil}
        mod.start(params, %{ctx | mission: mission})
    end
  end

  defp dispatch(_, %{kind: :start}, _), do: {:error, :mission_active}

  defp dispatch(spec, %{kind: :mission, mission: %{token: token} = mission} = ctx, %{token: token}) do
    spec.missions[mission.name].handle_event(ctx.name, mission.data, ctx)
  end

  # The actor has moved on or cancelled this phase. Acknowledge obsolete work.
  defp dispatch(_, %{kind: :mission} = ctx, _), do: ctx
  defp dispatch(_, %{kind: :remove} = ctx, reason), do: Transition.remove(ctx, reason)

  defp dispatch(%{module: mod}, %{kind: :create} = ctx, attrs) do
    if function_exported?(mod, :handle_create, 2), do: mod.handle_create(attrs, ctx), else: ctx
  end

  defp dispatch(%{module: mod}, %{kind: :info} = ctx, info) do
    if function_exported?(mod, :handle_info, 2),
      do: mod.handle_info(info, ctx),
      else: {:error, :unexpected_info}
  end

  defp dispatch(%{abilities: abilities}, %{kind: :event, name: :ew_expire_item} = ctx, payload)
       when is_map_key(abilities, EntiaWorld.Inventory),
       do: EntiaWorld.Inventory.expire(payload, ctx)

  defp dispatch(%{settles: settles}, %{kind: :message, name: "deadline"} = ctx, %{
         "of" => source,
         "id" => id
       })
       when is_map_key(settles, source) do
    EntiaWorld.Deadlines.deliver(ctx.world, settles[source], id)
    ctx
  end

  defp dispatch(%{module: mod}, ctx, payload) do
    fun = if ctx.kind == :event, do: :handle_event, else: :handle_message

    if function_exported?(mod, fun, 3),
      do: apply(mod, fun, [ctx.name, payload, ctx]),
      else: {:error, :unhandled_message}
  end

  defp removal(_, %{removal: nil} = ctx), do: {:ok, ctx}
  defp removal(_, %{kind: :create}), do: {:error, :removed_on_create}

  defp removal(mod, ctx) do
    if function_exported?(mod, :handle_remove, 2),
      do: Transition.normalize(mod.handle_remove(ctx.removal, ctx)),
      else: {:ok, ctx}
  end

  # Only new fields can introduce process-local terms into persistent state.
  defp changed_fields(%{revision: nil, record: nil}, state), do: state
  defp changed_fields(%{migrated: true}, state), do: state

  defp changed_fields(actor, state) do
    Map.reject(state, fn {key, value} -> Map.fetch(actor.state, key) === {:ok, value} end)
  end

  defp transform(laws, ctx) do
    Enum.reduce_while(laws, {:ok, ctx}, &apply_law/2)
  end

  defp apply_law({module, opts}, {:ok, ctx} = current) do
    if function_exported?(module, :apply, 2) do
      case Transition.normalize(module.apply(ctx, opts)) do
        {:ok, _} = result -> {:cont, result}
        error -> {:halt, error}
      end
    else
      {:cont, current}
    end
  end

  defp validate(spec, world, ctx, laws) do
    with :ok <- check_variant(spec, ctx),
         :ok <- Definition.validate(spec.fields, ctx.state),
         true <- Store.data?({ctx.changes, ctx.mission, ctx.outbox, ctx.removal, ctx.scene}),
         :ok <- Store.validate_outbox(world, ctx.outbox) do
      Enum.reduce_while(laws, :ok, fn law, _ -> check_law(law, ctx) end)
    else
      false -> {:error, :non_persistent_data}
      error -> error
    end
  end

  defp check_variant(%{variants: variants}, ctx) when map_size(variants) > 0 do
    if ctx.before[:variant] == ctx.state[:variant], do: :ok, else: {:error, :immutable_variant}
  end

  defp check_variant(_, _), do: :ok

  defp check_law({module, opts}, ctx) do
    result =
      if function_exported?(module, :validate, 2), do: module.validate(ctx, opts), else: :ok

    case result do
      :ok -> {:cont, :ok}
      {:error, _} = error -> {:halt, error}
    end
  end
end
