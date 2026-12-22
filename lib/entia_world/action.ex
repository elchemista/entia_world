defmodule EntiaWorld.Action do
  @moduledoc """
  What an actor can do, written where its state lives and called as a function.

      defmodule Realm.Ship do
        use EntiaWorld.Actor, type: :ship
        field :port, :id
        field :fuel, :number, default: 0, min: 0

        action dock(%{port: port}, ctx), params: [port: :id] do
          ctx |> set(:port, port) |> emit(:docked, port: port, ship: ctx.id)
        end
      end

      Realm.Ship.dock(ship, %{port: 7}, as: player)

  An action is a command: the actor authorizes it, its laws check the result and
  everything commits together. An ability declares actions in the same way.

  | Call | Use |
  | --- | --- |
  | `Ship.dock(actor, params, as: who)` | An intent. `authorize/3` decides. Also takes a record. |
  | `Ship.dock!(record, params)` | Trusted code that has already checked who asks. Joins its transaction. Returns the changed record. |
  | `Ship.dock(ctx, params)` | A step inside another action of the same actor. |

  ## One event starts the next action

  An actor says what it does when something happens elsewhere. The one that
  emits the event does not know who listens:

      defmodule Realm.Port do
        use EntiaWorld.Actor, type: :port
        field :visits, :integer, default: 0
        on :docked, run: :welcome, at: :port

        action welcome(_, ctx) do
          set(ctx, :visits, ctx.state.visits + 1)
        end
      end

  `at:` names the field of the event with the key of the listener, or a list of
  keys. The action receives the fields of the event and its `:source` address, or
  just the parameters it declares. A listener that no longer exists is skipped.

  By default the work is a durable message written with the event. The listener
  does it later, in its own process, once. A refusal there does not undo the
  event. With `now: true` the action joins the commit of the event: both happen
  or neither. Use it when a rule must never be seen half done.

  `from: :ship` reacts only to events of one actor type.
  """
  alias EntiaDB.Transaction
  alias EntiaWorld.{Actor, Definition, Record, Transition, World}
  @compile {:no_warn_undefined, EntiaDB.Ecto}

  # Calls made by the server on its own behalf. A principal is never this atom.
  @trusted :ew_trusted
  @depth {__MODULE__, :depth}
  @max_depth 16

  @type subject :: Actor.t() | struct() | {World.t(), Actor.address()}

  @doc "Declare an action and the functions that call it. Clauses and guards work as in `def`."
  defmacro action(head, opts \\ [], body) do
    {name, args, guard} = parse!(head)
    params = if match?([_, _], args), do: hd(args), else: quote(do: _)
    handler = handler(name)
    {body, inline} = Keyword.split(body, [:do, :else, :rescue, :catch, :after])

    signature = quote do: unquote(handler)(_, unquote(params), unquote(List.last(args)))
    signature = if guard, do: {:when, [], [signature, guard]}, else: signature

    quote do
      @action_options EntiaWorld.Action.options!(
                        @action_options,
                        unquote(name),
                        unquote(opts) ++ unquote(inline)
                      )
      unless Module.defines?(__MODULE__, {unquote(handler), 3}, :def) do
        @commands {unquote(name), :action, unquote(handler)}
        unquote(callers(name, handler))
      end

      @doc false
      def unquote(signature), unquote(body)
    end
  end

  @doc false
  def options!(actions, name, opts) do
    Map.update(actions, name, opts, fn previous ->
      Keyword.merge(previous, opts, fn
        _, value, value -> value
        key, _, _ -> raise ArgumentError, "conflicting #{key} for action #{name}"
      end)
    end)
  end

  defp callers(name, handler) do
    quote do
      @doc "Run `#{unquote(name)}` on an actor, a record or, inside another action, a proposal."
      def unquote(name)(subject, params \\ %{}, opts \\ [])

      def unquote(name)(%EntiaWorld.Transition{} = ctx, params, _),
        do: unquote(handler)(unquote(name), Map.new(params), ctx)

      def unquote(name)(subject, params, opts),
        do: EntiaWorld.Action.run(subject, unquote(name), params, opts)

      @doc "Run `#{unquote(name)}` as trusted code. Returns the changed record."
      def unquote(:"#{name}!")(record, params \\ %{}, opts \\ []),
        do: EntiaWorld.Action.run!(record, unquote(name), params, opts)
    end
  end

  defp parse!({:when, _, [head, guard]}) do
    {name, args, nil} = parse!(head)
    {name, args, guard}
  end

  defp parse!({name, _, args}) when is_atom(name) and is_list(args) and length(args) in 1..2,
    do: {name, args, nil}

  defp parse!(head) do
    raise ArgumentError, "write action name(params, ctx) do, got: #{Macro.to_string(head)}"
  end

  defp handler(name), do: :"__action_#{name}__"

  @doc "Run an action when an event names this actor. See the module documentation."
  defmacro on(event, opts) do
    quote do
      @listeners {unquote(event), unquote(opts)}
    end
  end

  @doc "Request an action as somebody. The answer is that of a command."
  @spec run(subject(), atom(), Actor.params(), keyword()) :: Actor.response()
  def run(subject, name, params, opts \\ [])
  def run(%Actor{} = actor, name, params, opts), do: Actor.command(actor, name, params, opts)

  def run({%World{} = world, address}, name, params, opts) do
    with {:ok, actor} <- World.get(world, address), do: Actor.command(actor, name, params, opts)
  end

  def run(%schema{} = record, name, params, opts) do
    run({world!(schema, opts), Record.address(record)}, name, params, opts)
  end

  @doc """
  Run an action on a record without asking who calls. Joins the caller's
  transaction, where a refusal rolls back. Alone it commits, or raises.
  """
  @spec run!(struct(), atom(), Actor.params(), keyword()) :: struct()
  def run!(%schema{} = record, name, params, opts \\ []) do
    world = world!(schema, opts)
    run = fn -> Record.command!(world, record, @trusted, name, Map.new(params), opts).record end

    if Transaction.database() do
      run.()
    else
      case World.transaction(world, run) do
        {:ok, record} -> record
        {:error, reason} -> raise "#{inspect(schema)} refused #{name}: #{inspect(reason)}"
      end
    end
  end

  defp world!(schema, opts) do
    opts[:world] || (function_exported?(schema, :__actor_world__, 0) && schema.__actor_world__()) ||
      raise ArgumentError,
            "pass world: or declare it with use EntiaWorld.Actor, world: {mod, fun}"
  end

  @doc false
  def trusted?(from), do: from == @trusted

  @doc false
  def listeners!(actors) do
    for {type, module} <- actors, {event, opts} <- module.__actor__().listeners do
      opts = Keyword.validate!(opts, [:run, :at, :from, now: false])
      action = Keyword.fetch!(opts, :run)
      spec = module.__actor__().commands[action]

      if is_nil(spec), do: raise(ArgumentError, "#{type} reacts with unknown action #{action}")
      unless is_atom(opts[:at]) and opts[:at], do: raise(ArgumentError, "missing at: in #{type}")

      if opts[:from] && not is_map_key(actors, opts[:from]),
        do: raise(ArgumentError, "#{type} reacts to unknown actor #{opts[:from]}")

      if module.__actor__().mode == :passive, do: raise(ArgumentError, "#{type} is passive")

      {event,
       %{
         type: type,
         action: action,
         params: Keyword.get(elem(spec, 2), :params),
         at: opts[:at],
         from: opts[:from],
         now: opts[:now]
       }}
    end
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  @doc false
  # Runs while the emitter is staged: reactions share its commit or its fate.
  def react(actor, %Transition{outbox: outbox} = ctx) do
    listeners = World.definition(actor.world).listeners

    for {:emit, event, fields} <- Enum.reverse(outbox),
        %{from: from} = listener <- Map.get(listeners, event, []),
        from in [nil, actor.type],
        key <- fields |> Map.get(listener.at) |> List.wrap() |> Enum.uniq() do
      react(actor.world, listener, key, params(listener, fields, actor), ctx.now)
    end

    :ok
  end

  defp params(%{params: nil}, fields, actor), do: Map.put(fields, :source, Actor.address(actor))
  defp params(%{params: declared}, fields, _), do: Map.take(fields, Keyword.keys(declared))

  defp react(world, %{type: type, action: action, now: now?}, key, params, now) do
    binding = Record.binding_for(World.definition!(world, type).module)
    address = {type, Record.address(binding, key)}
    request = {:command, action, params, @trusted}

    case World.get(world, address) do
      {:ok, _} when now? -> nested(fn -> Actor.transition!(world, address, request, now: now) end)
      {:ok, _} -> later(address, request)
      {:error, :not_found} -> :gone
      {:error, reason} -> Transaction.rollback(reason)
    end
  end

  defp later({type, id}, request) do
    Transaction.stage({:send, {:actor, type, id}, :ew_work, %{data: EntiaDB.etf(request)}, []})
  end

  # Two actors that answer each other in one commit would never end.
  defp nested(fun) do
    depth = Process.get(@depth, 0)
    if depth >= @max_depth, do: Transaction.rollback(:reaction_loop)
    Process.put(@depth, depth + 1)

    try do
      fun.()
    after
      if depth == 0, do: Process.delete(@depth), else: Process.put(@depth, depth)
    end
  end

  @doc false
  def check_listeners!(listeners) do
    for {event, _} <- listeners, do: Definition.identifier!(event)
    listeners
  end
end
