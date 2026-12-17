defmodule EntiaWorld.WorldCompatibilityTest do
  use ExUnit.Case, async: true

  alias EntiaWorld.World
  alias Realm.Empire

  @moduletag :tmp_dir

  # Simulate previous releases in the saved catalog using the same world namespace.
  setup %{tmp_dir: dir, schema: change} do
    opts = [path: Path.join(dir, "catalog.redb"), ruleset: :training]
    {:ok, w} = EntiaWorld.create(Realm, opts)
    on_exit(fn -> if Process.info(w.owner), do: EntiaWorld.close(w) end)
    {:ok, _} = World.create_actor(w, Empire, id: "ada", gold: 7)
    key = EntiaDB.object(:ew_world, w.id)
    {:ok, row} = EntiaDB.get(w.db, key)
    schema = :erlang.binary_to_term(row["schema"], [:safe])
    prior = change_schema(schema, change)
    {:ok, _} = EntiaDB.write(w.db, [{:patch, key, %{schema: EntiaDB.etf(prior)}}])
    :ok = EntiaWorld.close(w)
    %{opts: opts}
  end

  defp change_schema(schema, :world_version), do: %{schema | version: schema.version + 1}
  defp change_schema(schema, :grid), do: %{schema | cell_size: 32}
  defp change_schema(schema, :profile), do: put_in(schema.rulesets.training.laws, [])

  defp change_schema(schema, :lost_type),
    do: put_in(schema.actors[:removed], schema.actors.market)

  defp change_schema(schema, :newer_actor),
    do: update_in(schema.actors.empire.version, &(&1 + 1))

  defp change_schema(schema, :fields),
    do: update_in(schema.actors.empire.fields, &Map.delete(&1, :gold))

  defp change_schema(schema, :migration), do: put_in(schema.actors.empire.version, 0)

  for {change, error} <- [
        world_version: :world_downgrade,
        grid: :grid_changed,
        profile: :ruleset_changed,
        lost_type: {:missing_actor, :removed},
        newer_actor: {:actor_downgrade, :empire},
        fields: {:schema_changed, :empire},
        migration: {:missing_migration, :empire}
      ] do
    @tag schema: change
    test "refuses an incompatible #{change} without overwriting the saved catalog", %{opts: opts} do
      expected = unquote(Macro.escape(error))
      assert {:error, ^expected} = EntiaWorld.create(Realm, opts)
      assert {:error, ^expected} = EntiaWorld.create(Realm, Keyword.delete(opts, :ruleset))
    end
  end
end
