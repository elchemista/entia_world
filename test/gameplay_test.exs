defmodule EntiaWorld.GameplayTest do
  use ExUnit.Case, async: true

  alias Crypt.{Knight, Shrine, Skeleton}
  alias EntiaWorld.{Actor, World}
  alias Ironvale.{Forge, Player, Realm}

  @moduletag :tmp_dir

  defp open(module, dir) do
    {:ok, world} = EntiaWorld.create(module, path: Path.join(dir, "game.redb"))
    on_exit(fn -> if Process.info(world.owner), do: EntiaWorld.close(world) end)
    world
  end

  describe "the crypt" do
    setup %{tmp_dir: dir} do
      w = open(Crypt, dir)
      {:ok, knight} = World.create_actor(w, Knight, id: "Ada", x: 14)
      {:ok, skeleton} = World.create_actor(w, Skeleton, id: 2, x: 15, hp: 12)
      %{world: w, knight: knight, skeleton: skeleton}
    end

    test "at the radius boundary a shrine turns a hit into a kill and a single reward",
         %{world: w, knight: knight, skeleton: skeleton} do
      {:ok, shrine} = World.create_actor(w, Shrine, id: 3, x: 18, y: 4)
      {:ok, sub} = Actor.subscribe(knight, fields: [:xp])
      target = Actor.address(skeleton)
      assert :ok = Actor.command(knight, :strike, target: target)
      assert_receive {:delta, id, _, [{:change, _, %{"xp" => 10}, _}]} when id == sub.id, 2_000

      assert {:error, :not_found} = World.get(w, target)

      assert {:error, %EntiaDB.Error{code: :not_found}} =
               Actor.command(knight, :strike, target: target)

      assert {:ok, %{state: %{stamina: 4, xp: 10}}} = Actor.reload(knight)
      assert {:ok, %{queued_messages: 0}} = EntiaDB.metrics(w.db)
      assert is_nil(Actor.whereis(shrine))
    end

    test "outside the circle the target survives even in a neighboring cell",
         %{world: w, knight: knight, skeleton: skeleton} do
      {:ok, _} = World.create_actor(w, Shrine, id: 3, x: 19, y: 4)
      {:ok, sub} = Actor.subscribe(skeleton, fields: [:hp])
      assert :ok = Actor.command(knight, :strike, target: Actor.address(skeleton))
      assert_receive {:delta, id, _, [{:change, _, %{"hp" => 4}, _}]} when id == sub.id, 2_000
      assert {:ok, %{state: %{stamina: 4, xp: 0}}} = Actor.reload(knight)
      assert {:ok, %{queued_messages: 0}} = EntiaDB.metrics(w.db)
    end

    test "invalid targets roll back stamina and leave no mail",
         %{world: w, knight: knight} do
      {:ok, shrine} = World.create_actor(w, Shrine, id: 3)

      for {target, reason} <- [{Actor.address(shrine), :passive}, {{:missing, 1}, :unknown_actor}] do
        assert {:error, ^reason} = Actor.simulate(knight, :strike, target: target)
        assert {:error, ^reason} = Actor.command(knight, :strike, target: target)
      end

      assert {:ok, ^knight} = Actor.reload(knight)
      assert {:ok, %{queued_messages: 0}} = EntiaDB.metrics(w.db)
    end

    test "exhaustion cancels the proposed hit before the target wakes",
         %{world: w, skeleton: skeleton} do
      {:ok, tired} = World.create_actor(w, Knight, id: "Kit", stamina: 0)

      assert {:error, {:invalid_field, :stamina}} =
               Actor.command(tired, :strike, target: Actor.address(skeleton))

      assert {:ok, ^tired} = Actor.reload(tired)
      assert {:ok, ^skeleton} = Actor.reload(skeleton)
      assert is_nil(Actor.whereis(skeleton))
      assert {:ok, %{queued_messages: 0}} = EntiaDB.metrics(w.db)
    end
  end

  test "concurrent orders reserve the last ingot once and the winner receives it after reopening",
       %{tmp_dir: dir} do
    w = open(Realm, dir)
    {:ok, forge} = World.create_actor(w, Forge, id: 1, x: 0, y: 0)

    players =
      for id <- 1..16 do
        {:ok, player} = World.create_actor(w, Player, id: id, x: 1, y: 0)
        player.id
      end

    orders =
      players
      |> Task.async_stream(&Actor.command(forge, :craft, player_id: &1), timeout: :infinity)
      |> Enum.zip(players)

    assert [winner] = for({{:ok, :ok}, id} <- orders, do: id)
    assert 15 == Enum.count(orders, &match?({{:ok, {:error, :out_of_iron}}, _}, &1))
    assert {:ok, %{state: %{iron: 0}}} = Actor.reload(forge)
    assert {:ok, %{queued_messages: 1}} = EntiaDB.metrics(w.db)
    :ok = EntiaWorld.close(w)

    reopened = open(Realm, dir)
    {:ok, player} = World.get(reopened, {:player, winner})
    {:ok, sub} = Actor.subscribe(player, fields: [:inventory])
    {:ok, current} = Actor.reload(player)

    if current.state.inventory == [] do
      assert_receive {:delta, id, _, [{:change, _, %{"inventory" => _}, _}]} when id == sub.id,
                     5_000
    end

    assert {:ok, players} = World.find(reopened, type: :player)

    assert [{winner, ["Dawnblade"]}] ==
             for(p <- players, p.state.inventory != [], do: {p.id, p.state.inventory})

    assert {:ok, %{queued_messages: 0}} = EntiaDB.metrics(reopened.db)
  end
end
