defmodule EntiaWorld.Actor do
  @moduledoc """
  A versioned actor definition and a snapshot of one instance. The address
  is `{type, id}` within a world. Commands always reload authoritative state.
  A snapshot does not keep its actor running.
  """
  alias EntiaWorld.{Definition, Engine, Runtime, Store, Transition, World}

  defstruct [
    :data,
    :record,
    :world,
    :type,
    :id,
    :revision,
    :version,
    :state,
    :mission,
    migrated: false
  ]

  @type t :: %__MODULE__{
          data: term(),
          record: struct() | nil,
          world: World.t(),
          type: atom(),
          id: EntiaDB.key(),
          state: map(),
          revision: EntiaDB.revision() | nil,
          version: pos_integer() | nil,
          mission: map() | nil,
          migrated: boolean()
        }
  @type address :: {atom(), EntiaDB.key()}
  @type params :: map() | keyword()
  @type response :: :ok | EntiaWorld.result(term())

  @callback handle_create(map(), Transition.t()) :: Transition.result()
  @callback handle_activate(map(), Transition.t()) :: term()
  @callback handle_command(atom(), map(), Transition.t()) :: Transition.result()
  @callback handle_message(atom() | String.t(), map(), Transition.t()) :: Transition.result()
  @callback handle_event(atom(), map(), Transition.t()) :: Transition.result()
  @callback handle_call(term(), GenServer.from(), term()) :: {:reply, term(), term()}
  @callback handle_info(term(), Transition.t()) :: Transition.result()
  @callback handle_idle(term()) :: :hibernate | :passivate | :wait
  @callback handle_passivate(term()) :: term()
  @callback handle_remove(term(), Transition.t()) :: Transition.result()
  @callback authorize(atom(), term(), t()) :: :ok | {:error, term()}
  @callback migrate(pos_integer(), map()) :: map()
  @optional_callbacks handle_create: 2,
                      handle_activate: 2,
                      handle_command: 3,
                      handle_message: 3,
                      handle_event: 3,
                      handle_call: 3,
                      handle_info: 2,
                      handle_idle: 1,
                      handle_passivate: 1,
                      handle_remove: 2,
                      authorize: 3,
                      migrate: 2

  defmacro __using__(opts) do
    quote do
      @behaviour EntiaWorld.Actor
      use EntiaWorld.Definition
      use EntiaWorld.Assets

      import EntiaWorld.Actor,
        only: [
          ability: 1,
          ability: 2,
          runtime: 1,
          runtime: 2,
          settles: 1,
          belongs_to: 1,
          has_many: 1
        ]

      if opts = Keyword.get(unquote(opts), :record) do
        {fields, binding} = Keyword.pop(opts, :fields, [])
        for {name, type, rules} <- fields, do: field(name, type, rules)
        @actor_record binding
        @doc false
        def __actor_record__, do: @actor_record
      end

      if source = Keyword.get(unquote(opts), :world) do
        @actor_world source
        @doc false
        def __actor_world__ do
          {module, fun} = @actor_world
          apply(module, fun, [])
        end
      end

      @actor_type Keyword.fetch!(unquote(opts), :type)
      @actor_version Keyword.get(unquote(opts), :version, 1)
      @runtime {:on_demand, 30_000}
      for key <- [:abilities, :relations, :settled] do
        Module.register_attribute(__MODULE__, key, accumulate: true)
      end

      @before_compile EntiaWorld.Actor
    end
  end

  defmacro ability(mod, opts \\ []), do: quote(do: @abilities({unquote(mod), unquote(opts)}))

  defmacro runtime(mode, opts \\ []) do
    quote do
      @runtime {unquote(mode), Keyword.get(unquote(opts), :idle_timeout, 30_000)}
    end
  end

  @doc "Run the deadlines of a schema whose `address/1` names this actor. See `EntiaWorld.Deadlines`."
  defmacro settles(schema) do
    quote do
      @settled unquote(schema)
      @traits :atomic_mail
    end
  end

  defmacro belongs_to(type), do: quote(do: @relations({:belongs_to, unquote(type)}))
  defmacro has_many(type), do: quote(do: @relations({:has_many, unquote(type)}))

  defmacro __before_compile__(%{module: mod}) do
    spec = Definition.actor(mod)

    quote do
      def __actor__, do: unquote(Macro.escape(spec))
    end
  end

  @spec address(t() | Transition.t()) :: address()
  def address(actor), do: {actor.type, actor.id}
  def definition(actor), do: World.definition!(actor.world, actor.type)

  @doc "Capabilities inherited from the actor and all its abilities."
  def traits(actor), do: definition(actor).traits

  @doc "Check a capability without matching on actor type."
  def has_trait?(actor, trait), do: trait in traits(actor)

  @spec reload(t()) :: EntiaWorld.result(t())
  def reload(actor), do: World.get(actor.world, address(actor))

  @doc "An OTP name scoped to the open world. It resolves the replacement PID after a crash."
  @spec via(t()) :: GenServer.name()
  def via(actor), do: via(actor.world, address(actor))

  @doc "Resolve an actor by its world and address without loading a snapshot."
  @spec via(World.t(), address()) :: GenServer.name()
  def via(world, address), do: {:via, Registry, {EntiaWorld.Registry, {world.db, address}}}

  @spec whereis(t()) :: pid() | nil
  def whereis(actor), do: whereis(actor.world, address(actor))

  @doc "Find an active typed actor through the persistent object it represents."
  @spec by_record(World.t(), EntiaDB.identity()) :: {pid(), address()} | nil
  def by_record(world, identity) do
    case Registry.lookup(EntiaWorld.Registry, {:record, world.db, identity}) do
      [match] -> match
      [] -> nil
    end
  end

  @spec whereis(World.t(), address()) :: pid() | nil
  def whereis(world, address), do: GenServer.whereis(via(world, address))

  @doc """
  Synchronous OTP request to handle_call/3 for transient state such as session
  monitors. The callback receives the caller and local state only. Use command/4
  for gameplay mutations and send/4 for durable work.
  """
  def call(actor, request), do: Runtime.request(actor, request)

  @spec activate(t()) :: EntiaWorld.result(pid())
  def activate(actor), do: Runtime.activate(actor.world, address(actor))

  @spec deactivate(t()) :: :ok | {:error, :resident}
  def deactivate(actor), do: Runtime.deactivate(actor)

  def subscribe(actor, opts \\ []),
    do: EntiaDB.subscribe(actor.world.db, Store.identity(actor), opts)

  def actions(actor, as \\ nil) do
    for {name, {_, _, metadata}} <- definition(actor).commands,
        Engine.authorize(actor, name, as) == :ok,
        into: %{},
        do: {name, metadata}
  end

  def missions(actor, as \\ nil) do
    for name <- Map.keys(definition(actor).missions),
        Engine.authorize(actor, name, as) == :ok,
        do: name
  end

  @spec command(t(), atom(), params(), keyword()) :: response()
  def command(actor, name, params \\ %{}, opts \\ []) do
    dispatch(actor, {:command, name, Map.new(params), opts[:as]}, opts)
  end

  @doc """
  Serialize a trusted server operation on the addressed actor. Commands
  issued in the callback join its transaction. A nested call stays in
  the coordinator process so it cannot block on another participant.

  A conflict runs the callback again, up to `retries:` times (default: the
  world's `transaction_options`). The actor serves other work in between.
  """
  @spec transaction(World.t(), address(), (-> value), keyword()) ::
          {:ok, value} | {:error, term()}
        when value: var
  def transaction(world, address, operation, opts \\ []) do
    if EntiaDB.Transaction.database() do
      World.transaction(world, fn -> run_then(operation, opts[:after_commit]) end)
    else
      Runtime.transaction(world, address, operation, opts)
    end
  end

  defp run_then(operation, nil), do: operation.()

  defp run_then(operation, callback) do
    value = operation.()
    EntiaDB.Transaction.after_commit(callback)
    value
  end

  @doc """
  Execute commands under one optimistic commit. Each entry is an address,
  command name and parameter map. A rejection aborts all participants.
  Runtime-local state and external effects must not change in these commands.
  """
  @spec atomic(World.t(), [{address(), atom(), map()}], keyword()) :: EntiaWorld.result([term()])
  def atomic(world, commands, opts \\ []) do
    now = Keyword.get_lazy(opts, :now, fn -> System.system_time(:millisecond) end)

    World.transaction(
      world,
      fn ->
        for {address, name, params} <- commands do
          request = {:command, name, Map.new(params), opts[:as]}
          transition!(world, address, request, now: now).reply
        end
      end,
      Keyword.take(opts, [:retries])
    )
  end

  @doc """
  Stage a transition in the caller's world transaction. Reloads the authoritative
  state, including prior record changes. Aborts the whole attempt on failure.
  """
  @spec transition!(World.t(), address(), tuple(), keyword()) :: Transition.t()
  def transition!(world, address, request, opts \\ []) do
    unless EntiaDB.Transaction.database() == world.db and not is_nil(world.db),
      do: raise(ArgumentError, "world transaction required")

    with {:ok, actor} <- World.get(world, address),
         :ok <- owner(actor, opts[:owner]),
         {:ok, ctx} <- Runtime.stage(actor, request, opts) do
      ctx
    else
      {:error, reason} -> EntiaDB.Transaction.rollback(reason)
    end
  end

  defp owner(_, nil), do: :ok

  defp owner(%{record: row}, {key, value}) do
    if is_map(row) and Map.fetch(row, key) == {:ok, value}, do: :ok, else: {:error, :not_found}
  end

  defp dispatch(actor, request, opts) do
    if EntiaDB.Transaction.database() do
      ctx = transition!(actor.world, address(actor), request, opts)
      Engine.response({:ok, ctx})
    else
      Runtime.call(actor, request)
    end
  end

  @doc "Read an effective metric from current state, equipment, active items and spatial effects."
  @spec stat(t(), atom()) :: EntiaWorld.result(number())
  def stat(actor, name) do
    with {:ok, current} <- reload(actor) do
      Transition.stat(Engine.context(current, nil), name)
    end
  end

  @spec use_item(t(), atom(), keyword()) :: response()
  def use_item(actor, item, opts \\ []), do: command(actor, :use_item, %{item: item}, opts)
  @spec equip(t(), atom(), keyword()) :: response()
  def equip(actor, item, opts \\ []), do: command(actor, :equip, %{item: item}, opts)
  @spec unequip(t(), atom(), keyword()) :: response()
  def unequip(actor, slot, opts \\ []), do: command(actor, :unequip, %{slot: slot}, opts)

  @spec start_mission(t(), atom(), params(), keyword()) :: response()
  def start_mission(actor, name, params \\ %{}, opts \\ []) do
    dispatch(actor, {:start, name, Map.new(params), opts[:as]}, opts)
  end

  @spec simulate(t(), atom(), params(), keyword()) :: EntiaWorld.result(Transition.t())
  def simulate(actor, name, params \\ %{}, opts \\ []) do
    with {:ok, current} <- reload(actor) do
      Engine.prepare(
        current,
        {:command, name, Map.new(params), opts[:as]},
        current.data,
        opts[:now]
      )
    end
  end

  @spec simulate_mission(t(), atom(), params(), keyword()) :: EntiaWorld.result(Transition.t())
  def simulate_mission(actor, name, params \\ %{}, opts \\ []) do
    with {:ok, current} <- reload(actor) do
      Engine.prepare(current, {:start, name, Map.new(params), opts[:as]}, nil, opts[:now])
    end
  end

  @doc "Queues durable work. Inside a transaction the delivery is staged until commit."
  @spec send(t(), atom(), params(), keyword()) :: EntiaWorld.result(EntiaDB.revision() | :staged)
  def send(actor, name, payload \\ %{}, opts \\ []) do
    Store.enqueue(actor, :message, name, Map.new(payload), opts)
  end

  @spec event(t(), atom(), params(), keyword()) :: EntiaWorld.result(EntiaDB.revision() | :staged)
  def event(actor, name, payload \\ %{}, opts \\ []) do
    Store.enqueue(actor, :event, name, Map.new(payload), opts)
  end
end
