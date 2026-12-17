defmodule EntiaWorld.Placement do
  @moduledoc """
  Generate a cell on demand. Return `{slot, actor_module, attributes}` per
  object. The slot is a stable string within the placement and cell. Replaying a
  partially populated cell never resets an existing or depleted object.
  """
  alias EntiaWorld.{Definition, World}

  @callback place({integer(), integer()}, map()) :: [{String.t(), module(), map() | keyword()}]
  @callback key() :: String.t()

  defmacro __using__(opts) do
    quote do
      @behaviour EntiaWorld.Placement
      @placement_key Keyword.fetch!(unquote(opts), :key)
      @impl true
      def key, do: @placement_key
    end
  end

  @doc false
  def check!(mods) do
    entries =
      for mod <- mods do
        Definition.callback!(mod, :key, 0)
        key = mod.key()

        unless is_binary(key) and key != "",
          do: raise(ArgumentError, "placement requires a string key")

        {key, mod}
      end

    Definition.unique!(entries, :placement)
    mods
  end

  def populate(%{selector: %{cell_size: nil}}, _), do: {:error, :no_grid}

  def populate(world, {x, y} = cell) when is_integer(x) and is_integer(y) do
    spec = World.definition(world)

    context = %{
      seed: world.seed,
      world_id: world.id,
      version: spec.version,
      cell_size: spec.cell_size
    }

    entries =
      for mod <- spec.placements, entry <- mod.place(cell, context) do
        placement(world, cell, mod.key(), entry)
      end

    ids = for {id, _, _} <- entries, do: id

    cond do
      :invalid in entries -> {:error, :invalid_placement}
      length(ids) != MapSet.size(MapSet.new(ids)) -> {:error, :duplicate_slot}
      true -> Enum.reduce_while(entries, {:ok, []}, &create(&1, &2, world))
    end
  end

  def populate(_, _), do: {:error, :invalid_cell}

  defp placement(world, cell, key, {slot, module, attrs})
       when is_binary(slot) and slot != "" and is_atom(module) and
              (is_map(attrs) or is_list(attrs)) do
    {id(world, cell, key, slot), module, attrs}
  end

  defp placement(_, _, _, _), do: :invalid

  defp id(world, cell, key, slot) do
    input = :erlang.term_to_binary({world.id, cell, key, slot}, [:deterministic])
    "ew:" <> Base.url_encode64(:crypto.hash(:sha256, input), padding: false)
  end

  defp create({id, module, attrs}, {:ok, added}, world) do
    case World.create_actor(world, module, Map.put(Map.new(attrs), :id, id)) do
      {:ok, actor} -> {:cont, {:ok, [actor | added]}}
      {:error, :already_exists_or_removed} -> {:cont, {:ok, added}}
      error -> {:halt, error}
    end
  end
end
