defmodule EntiaWorld.Definition do
  @moduledoc false

  @types ~w(integer float number boolean string atom map list id vector2 address)a
  @reserved ~w(id type version revision mission world_id ew_version ew_mission)a

  defmacro __using__(_) do
    quote do
      import EntiaWorld.Definition, only: :macros
      import EntiaWorld.Transition
      import EntiaWorld.Action, only: [action: 2, action: 3, on: 2]
      @action_options %{}

      for name <- [
            :fields,
            :commands,
            :laws,
            :traits,
            :missions,
            :emitters,
            :reactions,
            :metrics,
            :listeners
          ] do
        Module.register_attribute(__MODULE__, name, accumulate: true)
      end
    end
  end

  defmacro metric(name, opts \\ []) do
    quote do
      opts = Keyword.validate!(unquote(opts), [:default, :min, :max, :public])
      @metrics {unquote(name), opts}
      field(unquote(name), :number, opts)
    end
  end

  defmacro mission(name, mod), do: quote(do: @missions({unquote(name), unquote(mod)}))
  defmacro emits(name, opts), do: quote(do: @emitters({unquote(name), unquote(opts)}))

  defmacro reacts_to(name, opts \\ []) do
    quote do
      @reactions {unquote(name), unquote(opts)}
    end
  end

  defmacro trait(name), do: quote(do: @traits(unquote(name)))

  defmacro field(name, type, opts \\ []) do
    quote do
      @fields {unquote(name), unquote(type), unquote(opts)}
    end
  end

  defmacro command(name, opts \\ []) do
    quote do
      @commands {unquote(name), unquote(opts)}
    end
  end

  defmacro law(module, opts \\ []) do
    quote do
      @laws {unquote(module), unquote(opts)}
    end
  end

  def list(mod, name), do: mod |> Module.get_attribute(name) |> Enum.reverse()

  def unique!(items, kind) do
    Enum.reduce(items, %{}, fn {name, value}, acc ->
      if Map.has_key?(acc, name), do: raise(ArgumentError, "duplicate #{kind} #{inspect(name)}")
      Map.put(acc, name, value)
    end)
  end

  def identifier!(name) do
    unless is_atom(name) and name not in [nil, true, false] and
             Regex.match?(~r/^(?!ew_)[a-z][a-z0-9_]*$/, Atom.to_string(name)) do
      raise ArgumentError, "invalid or reserved name #{inspect(name)}"
    end

    name
  end

  def version!(v) when is_integer(v) and v > 0, do: v
  def version!(_), do: raise(ArgumentError, "version must be a positive integer")

  def callback!(module, fun, arity) do
    Code.ensure_compiled!(module)

    unless function_exported?(module, fun, arity) do
      raise ArgumentError, "missing #{inspect(module)}.#{fun}/#{arity}"
    end
  end

  def component(mod) do
    %{
      fields: Enum.map(list(mod, :fields), &field_spec!/1),
      commands: Enum.map(list(mod, :commands), &command_spec!(mod, &1)),
      laws: list(mod, :laws),
      traits: list(mod, :traits),
      metrics: list(mod, :metrics),
      missions: list(mod, :missions),
      emits: list(mod, :emitters),
      reactions: EntiaWorld.Effect.reactions!(mod, list(mod, :reactions)),
      listeners: EntiaWorld.Action.check_listeners!(list(mod, :listeners))
    }
  end

  defp field_spec!({name, type, opts}) do
    if identifier!(name) in @reserved or type not in @types do
      raise ArgumentError, "invalid field #{name} of type #{type}"
    end

    opts = Keyword.validate!(opts, [:required, :default, :min, :max, :in, :public])

    if Keyword.has_key?(opts, :default) and not valid?(type, opts[:default], opts) do
      raise ArgumentError, "invalid default for #{name}"
    end

    {name, {type, opts}}
  end

  defp command_spec!(mod, {name, :action, handler}) do
    opts = Map.fetch!(Module.get_attribute(mod, :action_options), name)
    command_spec!(mod, {name, Keyword.put(opts, :with, handler)})
  end

  defp command_spec!(mod, {name, opts}) do
    fun = Keyword.get(opts, :with, :handle_command)

    for {key, type} <- Keyword.get(opts, :params, []) do
      unless is_atom(key) and type in @types,
        do: raise(ArgumentError, "invalid parameter #{inspect(key)}")
    end

    unless Module.defines?(mod, {fun, 3}, :def) do
      raise ArgumentError, "missing #{inspect(mod)}.#{fun}/3 for #{inspect(name)}"
    end

    {identifier!(name), {mod, fun, Keyword.delete(opts, :with)}}
  end

  def actor(mod) do
    abilities = list(mod, :abilities)
    options = unique!(abilities, :ability)
    parts = for {ab, _} <- abilities, do: Code.ensure_compiled!(ab).__ability__()
    components = [component(mod) | parts]
    relations = list(mod, :relations)

    references =
      for {:belongs_to, type} <- relations do
        {reference(identifier!(type)), {:id, []}}
      end

    fields = unique!(references ++ Enum.flat_map(components, & &1.fields), :field)
    art = EntiaWorld.Assets.compile!(mod, fields)
    fields = variant_field!(fields, art.variants)
    commands = unique!(Enum.flat_map(components, & &1.commands), :command)

    for part <- parts, field <- part.requires, not Map.has_key?(fields, field) do
      raise ArgumentError, "missing required field #{field} in #{inspect(mod)}"
    end

    laws = Enum.flat_map(components, & &1.laws)
    Enum.each(laws, &EntiaWorld.Law.check!(&1, fields))
    traits = components |> Enum.flat_map(& &1.traits) |> Enum.map(&identifier!/1) |> Enum.uniq()

    missions = unique!(Enum.flat_map(components, & &1.missions), :mission)

    for {_, mission} <- missions do
      callback!(mission, :start, 2)
      callback!(mission, :handle_event, 3)
    end

    {mode, timeout} = runtime!(mod, commands, missions)

    emits = EntiaWorld.Effect.emitters!(Enum.flat_map(components, & &1.emits), fields)
    reactions = Enum.flat_map(components, & &1.reactions)

    %{
      module: mod,
      type: identifier!(Module.get_attribute(mod, :actor_type)),
      version: version!(Module.get_attribute(mod, :actor_version)),
      fields: fields,
      commands: commands,
      abilities: options,
      laws: laws,
      traits: traits,
      missions: missions,
      interactions: EntiaWorld.Interaction.compile!(commands, missions),
      relations: relations,
      settles: settled(mod),
      visual: art.visual,
      art: art.art,
      variants: art.variants,
      metrics: unique!(Enum.flat_map(components, & &1.metrics), :metric),
      emits: emits,
      reactions: reactions,
      listeners: Enum.flat_map(components, & &1.listeners),
      mode: mode,
      idle_timeout: timeout
    }
  end

  defp settled(mod) do
    for schema <- list(mod, :settled), into: %{} do
      Code.ensure_compiled!(schema)

      unless Enum.any?([2, 3], &function_exported?(schema, :resolve, &1)),
        do: raise(ArgumentError, "missing #{inspect(schema)}.resolve/2 or /3")

      {schema.__schema__(:source), schema}
    end
  end

  defp variant_field!(fields, variants) when map_size(variants) == 0, do: fields

  defp variant_field!(fields, _) do
    if Map.has_key?(fields, :variant), do: raise(ArgumentError, "duplicate field :variant")
    Map.put(fields, :variant, {:atom, []})
  end

  def initial(spec, attrs) do
    defaults = defaults(spec.fields)

    case Map.get(attrs, :variant) do
      nil ->
        {:ok, Map.merge(defaults, attrs)}

      _ when map_size(spec.variants) == 0 ->
        {:ok, Map.merge(defaults, attrs)}

      key ->
        case Map.fetch(spec.variants, key) do
          {:ok, variant} -> {:ok, defaults |> Map.merge(variant.defaults) |> Map.merge(attrs)}
          :error -> {:error, :unknown_variant}
        end
    end
  end

  defp runtime!(mod, commands, missions) do
    {mode, timeout} = Module.get_attribute(mod, :runtime)

    unless mode in [:passive, :on_demand, :resident] and is_integer(timeout) and timeout > 0 do
      raise ArgumentError, "invalid runtime in #{inspect(mod)}"
    end

    if mode == :passive and (map_size(commands) > 0 or map_size(missions) > 0) do
      raise ArgumentError, "a passive actor cannot process commands or missions"
    end

    {mode, timeout}
  end

  # Only called with types from the compiled catalog.
  def reference(type), do: :"#{type}_id"

  def check_relations!(actors) do
    for {type, mod} <- actors, {kind, target} <- mod.__actor__().relations do
      unless Map.has_key?(actors, target),
        do: raise(ArgumentError, "unknown relation target #{target}")

      if kind == :has_many and {:belongs_to, type} not in actors[target].__actor__().relations do
        raise ArgumentError, "#{target} must declare belongs_to #{type}"
      end
    end
  end

  # A field nobody has set is nil, not missing: a rule that matches on it must
  # not be skipped in silence.
  def defaults(fields), do: Map.new(fields, fn {key, {_, opts}} -> {key, opts[:default]} end)

  def validate_params(nil, _), do: :ok

  def validate_params(params, values) do
    fields = Map.new(params, fn {key, type} -> {key, {type, [required: true]}} end)

    case validate(fields, values) do
      :ok -> :ok
      {:error, {_, key}} -> {:error, {:invalid_param, key}}
    end
  end

  def validate(fields, state) when is_map(state) do
    case Map.keys(state) -- Map.keys(fields) do
      [] -> Enum.find_value(fields, :ok, &field_error(&1, state))
      [key | _] -> {:error, {:unknown_field, key}}
    end
  end

  defp field_error({key, {type, opts}}, state) do
    unless valid?(type, Map.get(state, key), opts), do: {:error, {:invalid_field, key}}
  end

  defp valid?(_, nil, opts), do: not Keyword.get(opts, :required, false)

  defp valid?(type, value, opts) do
    matches?(type, value) and
      (is_nil(opts[:min]) or value >= opts[:min]) and
      (is_nil(opts[:max]) or value <= opts[:max]) and
      (is_nil(opts[:in]) or value in opts[:in])
  end

  defp matches?(:integer, v), do: is_integer(v)
  defp matches?(:float, v), do: is_float(v)
  defp matches?(:number, v), do: is_number(v)
  defp matches?(:string, v), do: is_binary(v) and String.valid?(v)
  defp matches?(:boolean, v), do: is_boolean(v)
  defp matches?(:atom, v), do: is_atom(v)
  defp matches?(:map, v), do: is_map(v)
  defp matches?(:list, v), do: is_list(v)
  defp matches?(:id, v), do: is_integer(v) or is_binary(v)
  defp matches?(:address, {type, id}), do: is_atom(type) and matches?(:id, id)
  defp matches?(:vector2, {x, y}), do: is_number(x) and is_number(y)
  defp matches?(_, _), do: false
end
