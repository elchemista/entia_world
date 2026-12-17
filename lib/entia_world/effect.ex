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
      unless is_atom(key) and (op == :set or (op in [:add, :multiply] and is_number(value))),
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

  @doc "Apply declared modifiers to a value without changing the actor's stored base stat."
  def modify(effects, key, base) do
    for effect <- effects, {field, op, value} <- effect.modifiers, field == key, reduce: base do
      current ->
        case op do
          :add -> current + value
          :multiply -> current * value
          :set -> value
        end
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
