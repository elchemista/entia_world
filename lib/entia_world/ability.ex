defmodule EntiaWorld.Ability do
  @moduledoc """
  Contributes traits, fields, commands, laws, missions and spatial effects to any actor. Declare dependencies
  with `use EntiaWorld.Ability, requires: [:fuel]`. Handlers receive
  `(command, params, ctx)` and can read their configuration in `ctx.opts`.
  """
  defmacro __using__(opts) do
    quote do
      use EntiaWorld.Definition
      @requires Keyword.get(unquote(opts), :requires, [])
      for name <- Keyword.get(unquote(opts), :traits, []), do: @traits(name)
      @before_compile EntiaWorld.Ability
    end
  end

  defmacro __before_compile__(%{module: mod}) do
    spec =
      Map.put(
        EntiaWorld.Definition.component(mod),
        :requires,
        Module.get_attribute(mod, :requires)
      )

    quote do
      def __ability__, do: unquote(Macro.escape(spec))
    end
  end
end
