defmodule EntiaWorld.Transition do
  @moduledoc """
  A proposed change. Return the updated context or `{:error, reason}`.
  The runtime validates it and commits state, deliveries and acknowledgement
  together. Callbacks can run again after a conflict. Keep external effects
  out of them.
  """
  defstruct [
    :world,
    :id,
    :type,
    :revision,
    :record,
    :before,
    :changes,
    :state,
    :mission,
    :now,
    :kind,
    :name,
    :from,
    :target,
    :scene,
    :local,
    :removal,
    opts: [],
    outbox: [],
    reply: :ok
  ]

  @type t :: %__MODULE__{}
  @type result :: t() | {:ok, t()} | {:error, term()}

  @doc "Calculate a metric against the current proposal, without persisting derived bonuses."
  def stat(ctx, name) do
    spec = EntiaWorld.Actor.definition(ctx)
    base = ctx.state[name]

    with true <- is_number(base),
         {:ok, effects} <- nearby_effects(ctx, spec) do
      items = EntiaWorld.Inventory.modifiers(ctx, spec.abilities)
      value = EntiaWorld.Effect.modify(items ++ effects, name, base)
      {:ok, bound(value, Map.get(spec.metrics, name, []))}
    else
      false -> {:error, :unknown_metric}
      error -> error
    end
  end

  defp bound(value, opts) do
    value = if opts[:min], do: max(value, opts[:min]), else: value
    if opts[:max], do: min(value, opts[:max]), else: value
  end

  defp nearby_effects(_, %{reactions: []}), do: {:ok, []}
  defp nearby_effects(ctx, _), do: EntiaWorld.World.effects(ctx)

  @doc "Archive the final public projection and its artwork with this commit."
  def capture(ctx, fields) when is_list(fields), do: %{ctx | scene: fields}

  @doc "Resolve nearby influences at the proposed position and run declared callbacks once."
  def apply_effects(ctx), do: EntiaWorld.Effect.react(ctx)

  @doc false
  def normalize(%__MODULE__{} = ctx), do: {:ok, ctx}
  def normalize({:ok, %__MODULE__{} = ctx}), do: {:ok, ctx}
  def normalize({:error, _} = error), do: error
  def normalize(_), do: {:error, :invalid_transition}

  def set(ctx, key, value), do: %{ctx | state: Map.put(ctx.state, key, value)}
  def reply(ctx, value), do: %{ctx | reply: value}
  def local(ctx, data), do: %{ctx | local: data}
  def remove(ctx, reason \\ :removed), do: %{ctx | removal: reason}
  def emit(ctx, name, fields \\ %{}), do: push(ctx, {:emit, name, Map.new(fields)})

  def deliver(ctx, {type, id}, name, payload \\ %{}, opts \\ []) do
    push(ctx, {:message, {type, id}, name, Map.new(payload), opts})
  end

  def schedule(ctx, name, opts \\ []) do
    {payload, opts} = Keyword.pop(opts, :payload, %{})
    push(ctx, {:event, {ctx.type, ctx.id}, name, Map.new(payload), opts})
  end

  @doc "Store a deadline of `EntiaWorld.Deadlines` with this change. Its key keeps it unique."
  def set_deadline(ctx, %_{} = record), do: push(ctx, {:deadline, record})

  def phase(%{mission: %{} = mission} = ctx, name, opts \\ []) do
    data = Keyword.get(opts, :data, mission.data)

    due =
      case Keyword.take(opts, [:after, :at]) do
        [] -> nil
        [after: ms] when is_integer(ms) and ms >= 0 -> ctx.now + ms
        [at: ms] when is_integer(ms) -> ms
      end

    # Several phases of a record can share one committed revision. A late
    # delivery must not match a later visit to the same phase in that batch.
    token =
      if ctx.record,
        do: {ctx.revision, name, System.unique_integer([:positive])},
        else: {ctx.revision, name}

    ctx = %{ctx | mission: %{mission | phase: name, data: data, due: due, token: token}}

    if due,
      do: push(ctx, {:mission, {ctx.type, ctx.id}, name, %{token: token}, [at: due]}),
      else: ctx
  end

  def complete(ctx), do: %{ctx | mission: nil}
  defp push(ctx, op), do: %{ctx | outbox: [op | ctx.outbox]}
end
