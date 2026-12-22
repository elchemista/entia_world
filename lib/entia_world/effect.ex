defmodule EntiaWorld.Effect do
  @moduledoc """
  A spatial influence. World.effects/1 finds sources in ascending priority
  order. Use modify/3 for temporary values or apply_effects/1 in a handler
  to run the actor's explicit reactions as part of the current transition.
  """
  alias EntiaWorld.{Actor, Definition, Transition, World}

  defmacro __using__(_) do
    quote do
      import EntiaWorld.Effect, only: [targets: 1, modifier: 3, priority: 1]
      @targets :all
      @priority 0
      Module.register_attribute(__MODULE__, :modifiers, accumulate: true)
      @before_compile EntiaWorld.Effect
    end
  end

  defmacro targets(types), do: quote(do: @targets(unquote(types)))
  defmacro priority(value), do: quote(do: @priority(unquote(value)))

  defmacro modifier(key, op, value) do
    quote do
      @modifiers {unquote(key), unquote(op), unquote(value)}
    end
  end

  defmacro __before_compile__(%{module: mod}) do
    targets = Module.get_attribute(mod, :targets)
    priority = Module.get_attribute(mod, :priority)
    modifiers = Definition.list(mod, :modifiers)
    unless is_integer(priority), do: raise(ArgumentError, "effect priority must be an integer")
    if targets != :all, do: Enum.each(targets, &Definition.identifier!/1)

    validate_modifiers!(modifiers)

    spec = %{targets: targets, modifiers: modifiers, priority: priority}

    quote do
      def __effect__, do: unquote(Macro.escape(spec))
    end
  end

  @doc false
  def validate_modifiers!(modifiers) do
    for {key, op, value} <- modifiers do
      unless is_atom(key) and
               (op == :set or (op in [:add, :multiply, :min, :max] and is_number(value))),
             do: raise(ArgumentError, "invalid modifier #{inspect({key, op, value})}")
    end

    modifiers
  end

  defp definition!(name) when is_atom(name) do
    if String.starts_with?(Atom.to_string(name), "Elixir.") do
      Definition.callback!(name, :__effect__, 0)
      name.__effect__()
    else
      Definition.identifier!(name)
      %{targets: :all, modifiers: [], priority: 0}
    end
  end

  @doc false
  def emitters!(entries, fields) do
    for {name, opts} <- entries do
      spec = definition!(name)
      radius = opts[:radius]
      priority = Keyword.get(opts, :priority, spec.priority)
      unless is_integer(priority), do: raise(ArgumentError, "effect priority must be an integer")

      bound =
        case Map.get(fields, radius) do
          {type, limits} when type in [:integer, :float, :number] -> limits[:max]
          _ -> radius
        end

      unless is_number(bound) and bound >= 0,
        do:
          raise(
            ArgumentError,
            "missing or invalid radius for #{name}, dynamic fields need a maximum"
          )

      %{
        name: name,
        radius: radius,
        bound: bound,
        options: opts,
        priority: priority,
        targets: spec.targets,
        modifiers: spec.modifiers
      }
    end
  end

  @doc false
  def reactions!(mod, entries) do
    for {name, opts} <- entries do
      definition!(name)
      callback = Keyword.validate!(opts, [:with])[:with]

      if callback && (not is_atom(callback) or not Module.defines?(mod, {callback, 2}, :def)),
        do: raise(ArgumentError, "missing #{inspect(mod)}.#{callback}/2")

      {name, mod, callback}
    end
  end

  @doc "Describe a compiled emitter for a configurable world or a persisted zone."
  @spec describe(map(), [atom() | String.t()]) :: map()
  def describe(emitter, vocabulary) do
    targets = if emitter.targets == :all, do: vocabulary, else: emitter.targets

    {property, radius} =
      case emitter.radius do
        fixed when is_number(fixed) -> {"fixed", fixed}
        key -> {to_string(key), emitter.options[:fallback] || 0.0}
      end

    modifiers =
      Map.new(emitter.modifiers, fn {key, op, value} ->
        {to_string(key), %{operation: to_string(op), value: value}}
      end)

    %{
      effect: to_string(emitter.options[:effect] || emitter.name),
      targets: Enum.map(targets, &to_string/1),
      priority: emitter.priority,
      radius_property: property,
      radius: radius,
      modifiers: modifiers
    }
  end

  @doc "Apply the modifiers of ordered influences to a set of named metrics in one pass."
  @spec resolve(map(), Enumerable.t()) :: {:ok, map()} | {:error, {:invalid_capability, term()}}
  def resolve(base, influences) do
    Enum.reduce_while(influences, {:ok, base}, fn influence, {:ok, values} ->
      strength = field(influence, :intensity, field(influence, :strength, 1))

      case apply_modifiers(values, field(influence, :modifiers, []), strength) do
        {:ok, _} = result -> {:cont, result}
        error -> {:halt, error}
      end
    end)
  end

  defp field(map, key, fallback), do: Map.get(map, to_string(key), Map.get(map, key, fallback))

  defp apply_modifiers(values, modifiers, strength) do
    Enum.reduce_while(modifiers, {:ok, values}, fn modifier, {:ok, acc} ->
      {key, op, amount} =
        case modifier do
          {_, _, _} = entry -> entry
          {key, rule} -> {key, field(rule, :operation, nil), field(rule, :value, nil)}
        end

      case adjust(Map.get(acc, key), op, amount, strength) do
        :invalid -> {:halt, {:error, {:invalid_capability, key}}}
        {:ok, value} -> {:cont, {:ok, Map.put(acc, key, value)}}
      end
    end)
  end

  defp adjust(x, op, _, s) when op in [:set, :min, :max, "set", "min", "max"] and s <= 0,
    do: {:ok, x}

  defp adjust(_, op, v, _) when op in [:set, "set"], do: {:ok, v}

  defp adjust(x, _, v, s) when not is_number(x) or not is_number(v) or not is_number(s),
    do: :invalid

  defp adjust(x, op, v, s) when op in [:add, "add"], do: {:ok, x + v * s}
  defp adjust(x, op, v, 1) when op in [:multiply, "multiply"], do: {:ok, x * v}
  defp adjust(x, op, v, s) when op in [:multiply, "multiply"], do: {:ok, x * (1 + (v - 1) * s)}
  defp adjust(x, op, v, _) when op in [:min, "min"], do: {:ok, min(x, v)}
  defp adjust(x, op, v, _) when op in [:max, "max"], do: {:ok, max(x, v)}
  defp adjust(_, _, _, _), do: :invalid

  @doc "Apply declared modifiers to a value without changing the actor's stored base stat."
  def modify(effects, key, base) do
    for effect <- effects, {field, op, value} <- effect.modifiers, field == key, reduce: base do
      current ->
        {:ok, adjusted} = adjust(current, op, value, 1)
        adjusted
    end
  end

  @doc false
  def react(%Transition{} = ctx) do
    actor = Actor.definition(ctx)

    with {:ok, effects} <- World.effects(ctx) do
      callbacks =
        for effect <- effects,
            {name, module, fun} <- actor.reactions,
            name == effect.name and not is_nil(fun),
            do: {module, fun, effect}

      Enum.reduce_while(callbacks, {:ok, ctx}, &react_to/2)
    end
  end

  defp react_to({module, fun, effect}, {:ok, current}) do
    case Transition.normalize(apply(module, fun, [effect, current])) do
      {:ok, %Transition{removal: nil}} = result -> {:cont, result}
      result -> {:halt, result}
    end
  end
end
