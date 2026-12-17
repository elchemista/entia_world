defmodule EntiaWorld.Item do
  @moduledoc """
  An item definition shared by a world. A slot identifies equipment. Consumables
  change base fields once or grant a modifier until their duration elapses.
  """
  alias EntiaWorld.{Assets, Definition, Effect}

  defmacro __using__(opts) do
    quote do
      use EntiaWorld.Assets
      import EntiaWorld.Item
      import EntiaWorld.Effect, only: [modifier: 3]
      Module.register_attribute(__MODULE__, :modifiers, accumulate: true)
      @item_key Keyword.fetch!(unquote(opts), :key)
      @duration 0
      @slot nil
      @before_compile EntiaWorld.Item
    end
  end

  defmacro slot(key), do: quote(do: @slot(unquote(key)))
  defmacro duration(ms), do: quote(do: @duration(unquote(ms)))
  def seconds(n) when is_integer(n), do: n * 1000

  defmacro __before_compile__(%{module: mod}) do
    duration = Module.get_attribute(mod, :duration)
    slot = Module.get_attribute(mod, :slot)
    if slot, do: Definition.identifier!(slot)

    unless is_integer(duration) and duration >= 0 and (is_nil(slot) or duration == 0),
      do: raise(ArgumentError, "equipment cannot expire and duration must be non-negative")

    modifiers = Effect.validate_modifiers!(Definition.list(mod, :modifiers))

    unless Enum.all?(modifiers, fn {_, _, value} -> is_number(value) end),
      do: raise(ArgumentError, "item modifiers must be numeric")

    item = %{
      key: Definition.identifier!(Module.get_attribute(mod, :item_key)),
      modifiers: modifiers,
      duration: duration,
      slot: slot,
      art: Assets.compile!(mod, %{}).art
    }

    quote do
      def __item__, do: unquote(Macro.escape(item))
    end
  end
end
