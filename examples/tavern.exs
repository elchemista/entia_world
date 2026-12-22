alias EntiaWorld.World
alias Tavern.{Cat, Chair, Guest, Kitchen, Room, Sitting}

path = Path.join(Examples.tmp_dir!(), "tavern.redb")
world = Tavern.open(path)
state = fn address -> with({:ok, actor} <- World.get(world, address), do: actor.state) end

{:ok, _} = World.create_actor(world, Kitchen, id: "main")
for id <- ["fire-1", "fire-2"], do: World.create_actor(world, Chair, id: id, table: "fire")
{:ok, ada} = World.create_actor(world, Guest, id: "ada")
{:ok, miro} = World.create_actor(world, Cat, id: "miro")
{:ok, room} = Room.start_link(world)

:ok = Sitting.sit(miro, chair: "fire-1")
{:error, :chair_taken} = Sitting.sit(ada, [chair: "fire-1"], as: "ada")

IO.puts(
  "The cat has the best chair. Ada stays on her feet: #{inspect(state.({:guest, "ada"})[:chair])}"
)

{:error, :sit_first} = Guest.order(ada, [dish: "stew", price: 4], as: "ada")
:ok = Sitting.sit(ada, [chair: "fire-2"], as: "ada")
:ok = Guest.order(ada, [dish: "stew", price: 4], as: "ada")
Process.sleep(100)
IO.puts("By the fire: #{inspect(Room.at(Room.directory(room), "fire"))}")
{board, _} = Room.board(room)
IO.puts("The board: #{inspect(board)}")

# The inn closes with the stew on the fire. It is served after it opens again.
GenServer.stop(room)
:ok = EntiaWorld.close(world)
Process.sleep(300)
world = Tavern.open(path)

served =
  Enum.find_value(1..200, fn _ ->
    {:ok, ada} = World.get(world, {:guest, "ada"})
    if ada.state.eaten == [], do: Process.sleep(10) && nil, else: ada.state
  end)

IO.puts("After the inn reopened, Ada ate #{inspect(served.eaten)} and has #{served.coins} coins.")
:ok = EntiaWorld.close(world)
