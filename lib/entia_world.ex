defmodule EntiaWorld do
  @moduledoc """
  Persistent actors for games, simulations and agents. Define an
  `EntiaWorld.Actor` and register it in an `EntiaWorld.World`. Opening
  the same definition, path and id resumes the world and pending work.
  """
  alias EntiaWorld.{Instance, World}

  @type result(value) :: {:ok, value} | {:error, term()}

  @spec create(module(), keyword()) :: result(World.t())
  def create(module, opts \\ []) do
    opts =
      Keyword.validate!(opts, [
        :id,
        :name,
        :seed,
        :ruleset,
        :path,
        :persistence,
        :workers,
        :projection,
        :cache_cells,
        :cache_idle
      ])

    id = opts[:id] || opts[:name] || "default"
    path = Path.expand(opts[:path] || "data/entia_world.redb")

    if is_binary(id) or is_integer(id) do
      case DynamicSupervisor.start_child(EntiaWorld.Worlds, {Instance, {module, path, id, opts}}) do
        {:ok, _pid, world} -> {:ok, world}
        {:error, {:already_started, _}} -> {:error, :already_open}
        error -> error
      end
    else
      {:error, :invalid_world_id}
    end
  end

  @spec close(World.t()) :: :ok | {:error, term()}
  def close(world), do: GenServer.stop(world.owner, :normal, :infinity)
end
