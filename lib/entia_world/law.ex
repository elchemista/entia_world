defmodule EntiaWorld.Law do
  @moduledoc """
  A pure rule on a proposed transition. Implement apply/2 to transform the
  proposal, validate/2 to check the final result, or both. All transformations
  run in declaration order before any final validation. Simulation uses the
  same pipeline as a commit.
  """
  alias EntiaWorld.Transition

  @callback apply(Transition.t(), keyword()) :: Transition.result()
  @callback validate(Transition.t(), keyword()) :: :ok | {:error, term()}
  @optional_callbacks apply: 2, validate: 2

  defmacro __using__(opts) do
    quote do
      @behaviour EntiaWorld.Law
      import EntiaWorld.Transition
      def __requires__, do: unquote(Keyword.get(opts, :requires, []))
    end
  end

  @doc false
  def check!({mod, opts}, fields) do
    Code.ensure_compiled!(mod)

    unless Keyword.keyword?(opts) and
             (function_exported?(mod, :apply, 2) or function_exported?(mod, :validate, 2)) do
      raise ArgumentError,
            "invalid law #{inspect(mod)}, expected apply/2 or validate/2 and keyword options"
    end

    if function_exported?(mod, :__requires__, 0) do
      for key <- mod.__requires__(),
          not Map.has_key?(fields, key),
          do: raise(ArgumentError, "missing required field #{key} for law #{inspect(mod)}")
    end
  end
end
