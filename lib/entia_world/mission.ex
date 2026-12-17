defmodule EntiaWorld.Mission do
  @moduledoc """
  One active mission per actor. Use `phase/3` to save progress and optionally
  schedule a wake-up. Call `complete/1` to finish. Each scheduled wake-up
  belongs to a specific phase revision and becomes obsolete when it changes.
  """
  alias EntiaWorld.Transition
  @callback start(map(), Transition.t()) :: Transition.result()
  @callback handle_event(atom(), map(), Transition.t()) :: Transition.result()

  defmacro __using__(_) do
    quote do
      @behaviour EntiaWorld.Mission
      import EntiaWorld.Transition
      import EntiaWorld.Mission
      @interaction []
      @before_compile EntiaWorld.Mission
    end
  end

  for key <- [:target_types, :target_traits, :requires, :range, :check, :label, :icon, :help] do
    defmacro unquote(key)(value) do
      key = unquote(key)

      quote do
        @interaction Keyword.put(@interaction, unquote(key), unquote(value))
      end
    end
  end

  defmacro presentation(do: block), do: block

  defmacro __before_compile__(%{module: mod}) do
    opts = Module.get_attribute(mod, :interaction)

    if opts != [] do
      quote do
        def __interaction__, do: unquote(Macro.escape(opts))
      end
    end
  end
end
