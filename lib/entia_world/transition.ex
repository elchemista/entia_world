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
    :before,
    :changes,
    :state,
    :mission,
    :now,
    :kind,
    :name,
    :from,
    :local,
    :removal,
    opts: [],
    outbox: [],
    reply: :ok
  ]

  @type t :: %__MODULE__{}
  @type result :: t() | {:ok, t()} | {:error, term()}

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

  def phase(%{mission: %{} = mission} = ctx, name, opts \\ []) do
    data = Keyword.get(opts, :data, mission.data)

    due =
      case Keyword.take(opts, [:after, :at]) do
        [] -> nil
        [after: ms] when is_integer(ms) and ms >= 0 -> ctx.now + ms
        [at: ms] when is_integer(ms) -> ms
      end

    token = {ctx.revision, name}
    ctx = %{ctx | mission: %{mission | phase: name, data: data, due: due, token: token}}

    if due,
      do: push(ctx, {:mission, {ctx.type, ctx.id}, name, %{token: token}, [at: due]}),
      else: ctx
  end

  def complete(ctx), do: %{ctx | mission: nil}
  defp push(ctx, op), do: %{ctx | outbox: [op | ctx.outbox]}
end
