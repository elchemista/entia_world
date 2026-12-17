Code.require_file("../examples/mining/load.exs", __DIR__)

defmodule EntiaWorld.MiningTest do
  use ExUnit.Case, async: true
  alias EntiaWorld.{Actor, World}

  @moduletag :tmp_dir

  test "the mission outlives both its worker and the database handle", %{tmp_dir: dir} do
    opts = [path: Path.join(dir, "mine.redb"), id: "mine", persistence: {:buffered, 25}]
    {:ok, world} = EntiaWorld.create(Mining.Universe, opts)

    {:ok, asteroid} =
      World.create_actor(world, Mining.Asteroid, id: 1, ore: 3, incoming: 3, x: 32)

    {:ok, a} = World.create_actor(world, Mining.Fleet, id: "a")
    {:ok, b} = World.create_actor(world, Mining.Fleet, id: "b")
    {:ok, c} = World.create_actor(world, Mining.Fleet, id: "c")
    assert [:mine] == Actor.missions(a)

    for fleet <- [a, b, c] do
      assert :ok =
               Actor.start_mission(fleet, :mine, target: Actor.address(asteroid), duration: 200)

      assert {:error, :mission_active} = Actor.start_mission(fleet, :mine)
      assert {:ok, %{mission: %{phase: :outbound, due: due}}} = Actor.reload(fleet)
      assert is_integer(due)
    end

    :ok = EntiaWorld.close(world)
    {:ok, reopened} = EntiaWorld.create(Mining.Universe, opts)
    on_exit(fn -> EntiaWorld.close(reopened) end)
    {:ok, sub} = EntiaDB.subscribe(reopened.db, {:events, "unloaded"})

    amounts =
      for _ <- [a, b, c] do
        assert_receive {:delta, id, _, [{:event, "unloaded", %{"amount" => amount}}]}
                       when id == sub.id,
                       4_000

        amount
      end

    assert [0, 1, 2] == Enum.sort(amounts)
    assert {:error, :not_found} = World.get(reopened, {:asteroid, 1})
    {:ok, fleets} = World.find(reopened, type: :fleet)
    assert 3 == Enum.sum(Enum.map(fleets, & &1.state.stock))

    for fleet <- fleets do
      assert is_nil(fleet.mission)
      assert fleet.state.cargo == 0
      assert fleet.state.x == 0
    end

    assert {:ok, %{queued_messages: 0}} = EntiaDB.metrics(reopened.db)
  end
end
