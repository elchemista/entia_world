defmodule EntiaWorld.Extension do
  @moduledoc """
  A collection of actors, laws and named rulesets that a world can include
  with a single extension declaration. Actor abilities, missions and effects
  come from the actors themselves. Nested extensions expand in source order.
  """

  alias EntiaWorld.Definition

  defmacro __using__(_) do
    quote do
      import EntiaWorld.Extension
      import EntiaWorld.Definition, only: [law: 1, law: 2]

      for key <- [:actors, :laws, :rulesets, :extensions] do
        Module.register_attribute(__MODULE__, key, accumulate: true)
      end

      @before_compile EntiaWorld.Extension
    end
  end

  defmacro actor(mod), do: quote(do: @actors(unquote(mod)))
  defmacro ruleset(name, opts), do: quote(do: @rulesets({unquote(name), unquote(opts)}))

  defmacro extension(mod) do
    quote do
      EntiaWorld.Definition.callback!(unquote(mod), :__extension__, 0)
      bundle = unquote(mod).__extension__()
      @extensions unquote(mod)
      for ext <- bundle.extensions, do: @extensions(ext)
      for actor <- bundle.actors, do: @actors(actor)
      for law <- bundle.laws, do: @laws(law)
      for profile <- bundle.rulesets, do: @rulesets(profile)
    end
  end

  defmacro __before_compile__(%{module: mod}) do
    bundle = Map.new([:actors, :laws, :rulesets, :extensions], &{&1, Definition.list(mod, &1)})
    Definition.unique!(Enum.map(bundle.extensions, &{&1, true}), :extension)

    quote do
      def __extension__, do: unquote(Macro.escape(bundle))
    end
  end
end
