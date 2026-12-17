defmodule EntiaWorld.World do
  @moduledoc """
  A compiled collection of actor types, world laws and optional grid.
  Instances have separate EntiaDB namespaces. Queries go directly to EntiaDB.
  """
  alias EntiaDB.World, as: Grid
  alias EntiaWorld.{Actor, Definition, Engine, Query, Runtime, Store}

  defstruct [
    :id,
    :name,
    :seed,
    :module,
    :ruleset,
    :db,
    :selector,
    :supervisor,
    :owner,
    :projection,
    :cells
  ]

  @type t :: %__MODULE__{
          id: EntiaDB.key(),
          module: module(),
          ruleset: atom() | nil,
          db: EntiaDB.db(),
          selector: Grid.t(),
          supervisor: pid() | nil,
          owner: pid() | nil,
          projection: [atom()] | nil,
          cells: map() | nil
        }

  defmacro __using__(opts) do
    quote do
      use EntiaWorld.Extension
      import EntiaWorld.World, only: [space: 2, clock: 1, visibility: 1]
      @world_version Keyword.get(unquote(opts), :version, 1)
      @grid nil
      @visibility nil
      @before_compile EntiaWorld.World
    end
  end

  defmacro space(:cartesian, opts) do
    quote do
      if Keyword.get(unquote(opts), :dimensions, 2) != 2,
        do: raise(ArgumentError, "only 2D grids are supported")

      @grid Keyword.fetch!(unquote(opts), :cell_size)
    end
  end

  defmacro clock(:realtime), do: :ok
  defmacro visibility(mod), do: quote(do: @visibility(unquote(mod)))

  defmacro __before_compile__(%{module: mod}) do
    types =
      for module <- Definition.list(mod, :actors) do
        spec = Code.ensure_compiled!(module).__actor__()
        {spec.type, module}
      end

    if types == [], do: raise(ArgumentError, "world requires an actor type")
    grid = Module.get_attribute(mod, :grid)
    if grid && not (is_number(grid) and grid > 0), do: raise(ArgumentError, "invalid cell size")
    visibility = Module.get_attribute(mod, :visibility)
    if visibility, do: Definition.callback!(visibility, :visible?, 2)

    actors = Definition.unique!(types, :actor)
    laws = Definition.list(mod, :laws)
    check_laws!(laws, actors)

    profiles = Enum.map(Definition.list(mod, :rulesets), &ruleset_spec!(&1, actors))

    spec = %{
      actors: actors,
      extensions: Definition.list(mod, :extensions),
      rulesets: Definition.unique!(profiles, :ruleset),
      cell_size: grid,
      version: Definition.version!(Module.get_attribute(mod, :world_version)),
      laws: laws,
      visibility: visibility
    }

    Definition.check_relations!(spec.actors)

    quote do
      def __world__, do: unquote(Macro.escape(spec))
    end
  end

  defp ruleset_spec!({name, opts}, actors) do
    opts = Keyword.validate!(opts, allow: Map.keys(actors), laws: [])
    allow = opts[:allow]

    unless is_list(allow) and allow != [] and Enum.all?(allow, &Map.has_key?(actors, &1)),
      do: raise(ArgumentError, "invalid actor list for ruleset #{inspect(name)}")

    extra =
      Enum.map(opts[:laws], fn
        mod when is_atom(mod) -> {mod, []}
        {mod, config} -> {mod, config}
      end)

    check_laws!(extra, Map.take(actors, allow))
    {Definition.identifier!(name), %{allow: allow, laws: extra}}
  end

  defp check_laws!(laws, actors) do
    for rule <- laws, {_, mod} <- actors, do: EntiaWorld.Law.check!(rule, mod.__actor__().fields)
  end

  @doc "Active laws for this world, including the selected ruleset."
  def laws(%{ruleset: nil} = world), do: definition(world).laws

  def laws(world) do
    spec = definition(world)
    spec.laws ++ Map.fetch!(spec.rulesets, world.ruleset).laws
  end

  @doc "Registered types with the given trait, including traits supplied by abilities."
  def types_with(world, trait) do
    for {type, mod} <- definition(world).actors, trait in mod.__actor__().traits, do: type
  end

  defp permitted?(%{ruleset: nil}, _type), do: :ok

  defp permitted?(world, type) do
    profile = Map.fetch!(definition(world).rulesets, world.ruleset)
    if type in profile.allow, do: :ok, else: {:error, :actor_not_allowed}
  end

  def definition(world), do: world.module.__world__()
  def definition!(world, type), do: Map.fetch!(definition(world).actors, type).__actor__()

  @spec create_actor(t(), module(), Actor.params()) :: EntiaWorld.result(Actor.t())
  def create_actor(world, module, attrs) do
    {id, state} = Map.pop(Map.new(attrs), :id)

    with true <- is_binary(id) or is_integer(id),
         {type, _} <- Enum.find(definition(world).actors, fn {_, mod} -> mod == module end),
         :ok <- permitted?(world, type),
         {:ok, actor} <- Engine.create(world, type, id, state) do
      start_actor(actor, module.__actor__().mode)
    else
      false -> {:error, :invalid_id}
      nil -> {:error, :unknown_actor}
      {:error, _} = error -> error
    end
  end

  defp start_actor(actor, :resident) do
    with {:ok, _pid} <- Actor.activate(actor), do: {:ok, actor}
  end

  defp start_actor(actor, _), do: {:ok, actor}

  @spec get(t(), Actor.address()) :: EntiaWorld.result(Actor.t())
  def get(world, {type, id}) do
    if Map.has_key?(definition(world).actors, type),
      do: Store.fetch(world, type, id),
      else: {:error, :unknown_actor}
  end

  @spec remove_actor(t(), Actor.address(), keyword()) :: Actor.response()
  def remove_actor(world, address, opts \\ []) do
    case get(world, address) do
      {:ok, actor} ->
        request = {:remove, :remove, Keyword.get(opts, :reason, :removed), opts[:as]}

        if Actor.definition(actor).mode == :passive do
          Engine.run(actor, request, world.db, nil, nil) |> Engine.response()
        else
          Runtime.call(actor, request)
        end

      {:error, :not_found} ->
        :ok

      error ->
        error
    end
  end

  @spec find(t(), keyword()) :: EntiaWorld.result([Actor.t()])
  def find(world, opts \\ []), do: Query.find(world, opts)

  @spec nearby(t(), {number(), number()}, keyword()) :: EntiaWorld.result([Actor.t()])
  def nearby(world, point, opts), do: Query.nearby(world, point, opts)

  @spec observe(t(), keyword()) :: EntiaWorld.result([map()])
  def observe(world, opts), do: Query.observe(world, opts)

  @spec effects(Actor.t() | EntiaWorld.Transition.t()) :: EntiaWorld.result([map()])
  def effects(actor), do: Query.effects(actor)

  @doc "Reads an actor's declared children from the native EntiaDB group."
  @spec children(Actor.t(), atom(), keyword()) :: EntiaWorld.result([Actor.t()])
  def children(actor, type, opts \\ []) do
    if {:has_many, type} in Actor.definition(actor).relations do
      Query.children(actor, type, opts)
    else
      {:error, :unknown_relation}
    end
  end

  @doc "Returns the coordinates of the cells currently cached for display."
  def cached_cells(world) do
    for {{:world_cell, _, _, x, y}, _, _} <- EntiaWorld.Cells.list(world), do: {x, y}
  end

  @doc "Waits for currently loaded projections. Returns the number synchronized."
  def sync_projection(world) do
    Enum.reduce_while(EntiaWorld.Cells.list(world), {:ok, 0}, fn {_, view, _}, {:ok, count} ->
      case EntiaDB.Cache.sync(view) do
        {:ok, _} -> {:cont, {:ok, count + 1}}
        {:error, :closed} -> {:cont, {:ok, count}}
        error -> {:halt, error}
      end
    end)
  end

  @doc "Reads native rows and a revision for a trusted backend consumer. Resume with subscribe/2 and since: revision."
  def snapshot(world, opts \\ []) do
    with {:ok, selector, opts} <- selector(world, opts) do
      EntiaDB.snapshot(world.db, selector, opts)
    end
  end

  @doc "Subscribes to a native projection. Use at: {x, y} for a cell and optionally type: for one actor family."
  def subscribe(world, opts \\ []) do
    with {:ok, selector, opts} <- selector(world, opts) do
      EntiaDB.subscribe(world.db, selector, Keyword.put_new(opts, :max_pending, 128))
    end
  end

  defp selector(world, opts) do
    {point, opts} = Keyword.pop(opts, :at)
    {type, opts} = Keyword.pop(opts, :type)

    with {:ok, selector} <- cell(world, point) do
      cond do
        is_nil(type) -> {:ok, selector, opts}
        Map.has_key?(definition(world).actors, type) -> {:ok, Grid.of_type(selector, type), opts}
        true -> {:error, :unknown_actor}
      end
    end
  end

  defp cell(world, nil), do: {:ok, world.selector}
  defp cell(%{selector: %{cell_size: nil}}, _), do: {:error, :no_grid}
  defp cell(world, {x, y}), do: {:ok, Grid.cell(world.selector, x, y)}
end
