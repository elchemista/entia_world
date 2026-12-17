alias EntiaWorld.{Actor, World}
alias Realm.{Empire, Market}

dir = Examples.tmp_dir!()
{:ok, world} = EntiaWorld.create(Realm, path: Path.join(dir, "realm.redb"))

try do
  {:ok, empire} = World.create_actor(world, Empire, id: "Ada", x: 14)
  {:ok, _market} = World.create_actor(world, Market, id: "Harbor", x: 18)

  :ok = Actor.call(empire, :join)
  IO.puts("Connected sessions: #{Actor.call(empire, :sessions)}")

  {:ok, [market]} = World.nearby(world, {14, 0}, radius: 5, trait: :tradable)
  IO.puts("Trading with #{market.id}")
  :ok = Actor.command(empire, :collect, gold: 8)
  {:ok, current} = Actor.reload(empire)
  IO.puts("Treasury: #{current.state.gold} gold after the market bonus")
after
  EntiaWorld.close(world)
  File.rm_rf!(dir)
end
