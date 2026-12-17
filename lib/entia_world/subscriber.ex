defmodule EntiaWorld.Subscriber do
  @moduledoc """
  Best-effort notification of committed domain events. Handlers run in the
  committing process and must return quickly. Use durable deliveries for work
  that must survive a crash.
  """
  require Logger

  @callback handle_event(atom() | String.t(), map(), map()) :: term()

  defmacro __using__(opts) do
    quote do
      @behaviour EntiaWorld.Subscriber
      def topics, do: unquote(Keyword.fetch!(opts, :topics))
    end
  end

  @doc false
  def index!(modules) do
    entries =
      for mod <- modules do
        EntiaWorld.Definition.callback!(mod, :topics, 0)
        topics = mod.topics()

        unless is_list(topics) and topics != [] and
                 Enum.all?(topics, &(is_atom(&1) or is_binary(&1))),
               do: raise(ArgumentError, "invalid topics for #{inspect(mod)}")

        for name <- Enum.uniq(topics), do: {name, mod}
      end

    entries |> List.flatten() |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  def notify(_, %{outbox: []}, _), do: :ok

  def notify(actor, ctx, revision) do
    subscribers = EntiaWorld.World.definition(actor.world).subscribers
    metadata = %{world: actor.world, source: EntiaWorld.Actor.address(actor), revision: revision}

    for {:emit, name, fields} <- Enum.reverse(ctx.outbox),
        sub <- Map.get(subscribers, name, []) do
      deliver(sub, name, fields, metadata)
    end

    :ok
  end

  defp deliver(sub, name, fields, metadata) do
    sub.handle_event(name, fields, metadata)
  catch
    kind, reason ->
      Logger.error(
        "Subscriber #{inspect(sub)} failed after commit: #{Exception.format(kind, reason, __STACKTRACE__)}"
      )
  end
end
