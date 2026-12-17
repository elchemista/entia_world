defmodule EntiaWorld.Extension do
  @moduledoc """
  Bundle actors, items, catalogs, laws, rulesets and world callbacks with
  a single extension declaration. Abilities, missions and effects come from
  the actors themselves. Nested extensions expand in source order.
  """

  alias EntiaWorld.Definition

  @groups ~w(actors laws rulesets extensions catalogs entries items placements sensors subscribers recovery_checks)a

  defmacro __using__(_) do
    quote do
      import EntiaWorld.Extension
      import EntiaWorld.Definition, only: [law: 1, law: 2]

      for key <- unquote(@groups) do
        Module.register_attribute(__MODULE__, key, accumulate: true)
      end

      @before_compile EntiaWorld.Extension
    end
  end

  defmacro actor(mod), do: quote(do: @actors(unquote(mod)))
  defmacro ruleset(name, opts), do: quote(do: @rulesets({unquote(name), unquote(opts)}))

  defmacro catalog(kind, opts \\ []), do: quote(do: @catalogs({unquote(kind), unquote(opts)}))

  defmacro entry(kind, key, module, opts \\ []) do
    quote do
      @entries {unquote(kind), unquote(key), unquote(module),
                Keyword.get(unquote(opts), :order, 100)}
    end
  end

  defmacro item(mod), do: quote(do: @items(unquote(mod)))
  defmacro placement(mod), do: quote(do: @placements(unquote(mod)))
  defmacro sensor(mod), do: quote(do: @sensors(unquote(mod)))
  defmacro subscriber(mod), do: quote(do: @subscribers(unquote(mod)))
  defmacro recovery(mod), do: quote(do: @recovery_checks(unquote(mod)))

  defmacro extension(mod) do
    quote do
      EntiaWorld.Definition.callback!(unquote(mod), :__extension__, 0)
      bundle = unquote(mod).__extension__()
      @extensions unquote(mod)
      for key <- unquote(@groups), value <- Map.fetch!(bundle, key) do
        Module.put_attribute(__MODULE__, key, value)
      end
    end
  end

  defmacro __before_compile__(%{module: mod}) do
    bundle = Map.new(@groups, &{&1, Definition.list(mod, &1)})
    Definition.unique!(Enum.map(bundle.extensions, &{&1, true}), :extension)

    quote do
      def __extension__, do: unquote(Macro.escape(bundle))
    end
  end
end
