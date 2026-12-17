defmodule EntiaWorld.ExtensionTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.{Actor, Effect, World}
  alias Playground.{City, Courier, Fair}
  alias Realm.{Empire, Market}

  @moduletag :tmp_dir

  defp open(module, opts) do
    assert {:ok, w} = EntiaWorld.create(module, opts)
    on_exit(fn -> if Process.info(w.owner), do: EntiaWorld.close(w) end)
    w
  end

  setup %{tmp_dir: dir}, do: %{opts: [path: Path.join(dir, "extensions.redb")]}

  test "an extension composes actor and ability traits, commands and missions", %{opts: opts} do
    w = open(City, opts)
    assert [Playground.Festivals] == World.definition(w).extensions
    {:ok, actor} = World.create_actor(w, Courier, id: 1)
    {:ok, shop} = World.create_actor(w, Market, id: 1, x: -1)
    assert [:mobile, :trader] == Actor.traits(actor)
    assert Actor.has_trait?(actor, :trader)
    assert [:festival] == Actor.missions(actor)
    assert Map.has_key?(Actor.actions(actor), :collect)
    assert [:market] == World.types_with(w, :tradable)
    assert {:ok, [^actor]} = World.find(w, trait: :mobile, limit: 1)
    assert {:ok, [^shop]} = World.nearby(w, {0, 0}, radius: 2, trait: :tradable)
    assert {:ok, []} = World.nearby(w, {0, 0}, radius: 2, trait: :trader, type: :market)

    assert {:ok, [%{type: :market}]} =
             World.observe(w, as: actor, radius: 2, trait: :tradable, limit: 1)

    assert {:ok, []} = World.find(w, trait: :unknown)
    assert nil == Actor.whereis(shop)
    {:ok, sub} = Actor.subscribe(actor, fields: [:gold])
    assert :ok == Actor.start_mission(actor, :festival)
    assert_receive {:delta, id, _, [{:change, _, %{"gold" => 1}, _}]} when id == sub.id, 2_000
    assert {:ok, %{mission: nil}} = Actor.reload(actor)
  end

  test "an effect uses the radius of each source and the proposed position of the target", %{
    opts: opts
  } do
    w = open(City, opts)
    {:ok, a} = World.create_actor(w, Courier, id: 1, x: 0, gold: 3)
    {:ok, fair} = World.create_actor(w, Fair, id: 2, x: 16)
    {:ok, small} = World.create_actor(w, Market, id: 3, x: 18, reach: 2)
    {:ok, large} = World.create_actor(w, Market, id: 4, x: 18, reach: 3)
    assert {:ok, []} = World.effects(a)
    assert {:ok, %{changes: %{gold: 10, x: 15}}} = Actor.simulate(a, :move, x: 15)
    assert {:ok, ^a} = Actor.reload(a)
    assert :ok == Actor.command(a, :move, x: 15)
    assert {:ok, %{state: %{gold: 10}}} = Actor.reload(a)
    assert {:ok, effects} = World.effects(a)
    assert [{:fair, 2}, {:market, 4}] == Enum.map(effects, & &1.source)
    assert [5, 3] == Enum.map(effects, & &1.options[:radius])
    assert 10 == Effect.modify(effects, :gold, 3)
    assert 3 == Effect.modify(effects, :unaffected, 3)
    for source <- [fair, small, large], do: assert(is_nil(Actor.whereis(source)))
    assert :ok == World.remove_actor(w, Actor.address(large))
    assert {:ok, [%{source: {:fair, 2}}]} = World.effects(a)
  end

  test "a law can reject a move after the market bonus without changing cells", %{opts: opts} do
    w = open(City, opts)
    {:ok, courier} = World.create_actor(w, Courier, id: "ada", x: 0, gold: 5)
    {:ok, market} = World.create_actor(w, Market, id: 2, x: 17, reach: 0)
    assert {:error, :audit} = Actor.simulate(courier, :move, x: 17)
    assert {:error, :audit} = Actor.command(courier, :move, x: 17)
    assert {:ok, ^courier} = Actor.reload(courier)
    assert {:ok, [^courier]} = World.nearby(w, {0, 0}, radius: 0)
    assert {:ok, [^market]} = World.nearby(w, {17, 0}, radius: 0)
    assert :ok = Actor.command(courier, :move, x: 16)
    assert {:ok, %{state: %{gold: 5, x: 16}}} = Actor.reload(courier)
  end

  test "cached observations filter traits before the result limit", %{opts: opts} do
    w = open(City, opts)
    {:ok, courier} = World.create_actor(w, Courier, id: 1)
    {:ok, _} = World.create_actor(w, Fair, id: 2)
    {:ok, market} = World.create_actor(w, Market, id: 3)
    query = [as: courier, radius: 1, limit: 1, trait: :tradable]
    assert {:ok, [%{id: 3, type: :market}]} = World.observe(w, query)
    assert {:ok, 1} = World.sync_projection(w)
    assert :ok = World.remove_actor(w, Actor.address(market))
    assert {:ok, 1} = World.sync_projection(w)
    assert {:ok, []} = World.observe(w, query)
    assert {:ok, []} = World.observe(w, [fresh: true] ++ query)
    assert is_nil(Actor.whereis(courier))
  end

  test "rulesets are scoped to one saved instance and affect preview, commands and mail", %{
    opts: opts
  } do
    assert {:error, :unknown_ruleset} = EntiaWorld.create(Realm, opts ++ [ruleset: :invented])
    w = open(Realm, opts ++ [ruleset: :training])
    other = open(Realm, opts ++ [id: "live"])
    {:ok, a} = World.create_actor(w, Empire, id: 1)
    {:ok, b} = World.create_actor(other, Empire, id: 1)
    assert {:error, :actor_not_allowed} = World.create_actor(w, Market, id: 2)
    assert {:ok, _} = World.create_actor(other, Market, id: 2)
    assert {:ok, %{changes: %{gold: 10}}} = Actor.simulate(a, :collect, gold: 50)
    assert :ok = Actor.command(a, :collect, gold: 50)
    assert {:ok, %{state: %{gold: 10}}} = Actor.reload(a)
    assert :ok = Actor.command(b, :collect, gold: 50)
    assert {:ok, %{state: %{gold: 54}}} = Actor.reload(b)
    :ok = EntiaWorld.close(w)
    assert {:error, :world_options_mismatch} = EntiaWorld.create(Realm, opts ++ [ruleset: nil])
    reopened = open(Realm, opts)
    assert :training == reopened.ruleset
    {:ok, c} = World.create_actor(reopened, Empire, id: 3)
    {:ok, sub} = Actor.subscribe(c, fields: [:gold])
    {:ok, _} = Actor.send(c, :tribute, gold: 90)
    assert_receive {:delta, id, _, [{:change, _, %{"gold" => 10}, _}]} when id == sub.id, 2_000
  end

  test "worlds saved before rulesets retain actors and default policies", %{opts: opts} do
    w = open(Realm, opts)
    {:ok, actor} = World.create_actor(w, Empire, id: "ada", gold: 70)
    key = EntiaDB.object(:ew_world, w.id)
    {:ok, fields} = EntiaDB.get(w.db, key)

    old = fn name, drop ->
      fields[name] |> :erlang.binary_to_term([:safe]) |> Map.drop(drop) |> EntiaDB.etf()
    end

    schema = old.("schema", [:rulesets, :extensions])
    settings = old.("settings", [:ruleset])
    {:ok, _} = EntiaDB.write(w.db, [{:put, key, %{schema: schema, settings: settings}}])
    :ok = EntiaWorld.close(w)
    reopened = open(Realm, opts)
    assert is_nil(reopened.ruleset)
    assert {:ok, %{state: %{gold: 70}}} = World.get(reopened, Actor.address(actor))
    assert is_pid(Actor.whereis(reopened, Actor.address(actor)))
  end

  test "actor validation checks the final state after the ruleset transforms it", %{opts: opts} do
    w = open(City, opts ++ [ruleset: :audit])
    {:ok, a} = World.create_actor(w, Courier, id: 1)
    assert {:error, :audit} = Actor.simulate(a, :collect, gold: 50)
    assert {:error, :audit} = Actor.command(a, :collect, gold: 50)
    assert {:ok, ^a} = Actor.reload(a)
  end
end
