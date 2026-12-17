# Build a woodland adventure

Run `mix run examples/woodland.exs`. Ada equips boots, drinks a tonic, gathers herbs and walks into sunlight. Her speed doubles when she leaves the shade. [The runnable example](../examples/woodland.exs) uses a temporary database.

```elixir
alias EntiaWorld.{Actor, World}

{:ok, world} = EntiaWorld.create(Woodland)
{:ok, [grove]} = World.populate(world, {0, 0})
{:ok, ada} = World.create_actor(world, Woodland.Ranger, id: "Ada", variant: :scout)
```

The snippets below show the parts you can change. They assume a fresh world and the [Woodland modules](../examples/woodland) from the checkout.

## Add a whole adventure to another world

```elixir
defmodule MyRealm do
  use EntiaWorld.World
  space :cartesian, cell_size: 16
  extension Woodland.Adventure
end
```

[Woodland.Adventure](../examples/woodland/adventure.ex) groups the declarations. You can also put each line directly in your world.

```elixir
use EntiaWorld.Extension

actor Woodland.Ranger
actor Woodland.Grove
item Woodland.Boots
item Woodland.Tonic
placement Woodland.Forest
sensor Woodland.Sight
catalog :recipe, discover: Woodland.Herbs
recovery Woodland.RestoreSight
```

Compile the types once. Spawn individual actors at any time with `World.create_actor/3`. See [adding a type](guide.md#adding-a-new-type) for an existing world.

## Give scouts different gear and artwork

```elixir
# Woodland.Ranger
ability EntiaWorld.Inventory
metric :speed, default: 10, max: 40

visual do
  sprite "ranger.webp"
  anchor 0.5, 1
  animation :idle, "idle"
  sound :step, "step.ogg"
end

variant :scout do
  defaults speed: 12, inventory: %{boots: 1, tonic: 2}
  sprite "scout.webp"
  animation :moving, "run"
end
```

The scout inherits the idle animation and step sound. Explicit creation values override variant defaults. The variant key stays fixed for the actor's lifetime. Adding the first variant introduces a public `:variant` field, so version and migrate an existing type. Keep previously saved variant and item keys available when reopening a world.

```elixir
%{actors: actors, items: items, version: hash} = World.assets(world)
%{sprite: "scout.webp"} = World.presentation(world, :ranger, :scout)
```

Send the manifest once and cache it by content hash. Send the actor type and variant with positions. The manifest includes permitted actor types and item artwork. Inventory counts, variant defaults and handler modules stay on the server. Asset names in this example are illustrative. Your client resolves the paths, renders models or sprites and plays sounds.

## Let the terrain change a stat

```elixir
# Woodland.Boots
use EntiaWorld.Item, key: :boots
slot :feet
modifier :speed, :add, 4

# Woodland.Tonic
use EntiaWorld.Item, key: :tonic
duration seconds(60)
modifier :speed, :multiply, 1.5

# Woodland.Grove
use EntiaWorld.Zone, type: :grove, max_radius: 10
trait :harvestable
emits Woodland.Shade, radius: :radius
```

[Shade](../examples/woodland/shade.ex) multiplies speed by 0.5. The [ranger](../examples/woodland/ranger.ex) declares `reacts_to Woodland.Shade`.

```elixir
:ok = Actor.equip(ada, :boots)
:ok = Actor.use_item(ada, :tonic)
{:ok, 12.0} = Actor.stat(ada, :speed)   # (12 + 4) × 1.5 × 0.5
```

Read `stat(ctx, :speed)` inside a handler to include proposed changes. The engine starts with base speed, applies equipment by slot, timed items by key, then nearby effects by priority. It clamps the result to the metric bounds. The stored base stays at 12.

- `Actor.unequip(ada, :feet)` returns the boots to the bag. Equipping a replacement returns the previous item automatically.
- A second tonic refreshes the deadline. EntiaDB saves consumption and the expiry event together. A late event for an old deadline cannot remove a refreshed bonus. Reads ignore expired bonuses immediately.
- An item without a slot or duration changes the base value once. A handler can grant an item with `EntiaWorld.Inventory.give(ctx, :tonic)`.

## Let a player or agent choose an action

```elixir
# Ranger
trait :forager
command :inspect, target_traits: [:zone], range: 4, label: "Inspect"
mission :gather, Woodland.Gather

# Gather
use EntiaWorld.Mission
target_traits [:harvestable]
requires [:forager]
range 3

presentation do
  label "Gather herbs"
  icon "leaf"
end
```

```elixir
{:ok, actions} = World.interactions(ada, grove)
# [%{action: :gather, kind: :start, available: true, ...},
#  %{action: :inspect, kind: :command, available: true, ...}]

target = Actor.address(grove)
{:ok, preview} = Actor.simulate_mission(ada, :gather, target: target)
:ok = Actor.start_mission(ada, :gather, target: target)
```

At four tiles, inspect is available and gather reports `:out_of_range`. Outside Ada's sight, the grove returns `:not_found`. The menu, preview and execution share target checks. Each checks authorization. Pass `as: principal` in the options to use your game's identity. The handler gets the target snapshot in `ctx.target`. EntiaDB checks its revision when committing the action.

A matching target type **or** trait qualifies. The source must have **all** required traits. For a custom condition use `check: {MyRules, :can_gather}`. The function takes the source and target and returns `:ok` or `{:error, reason}`. Keep it pure. A menu describes what is available now. Handlers and laws can still reject an action.

[Gather](../examples/woodland/gather.ex) saves the next phase and grants a tonic on completion. If a later phase needs the target, save its address in the phase data and check it again then.

## Generate a cell when someone explores it

```elixir
# Woodland.Forest
use EntiaWorld.Placement, key: "forest"

def place({x, y}, ctx) do
  radius = 2 + :erlang.phash2({ctx.seed, x, y}, 2)
  [{"grove", Woodland.Grove, x: x * ctx.cell_size + 2, y: y * ctx.cell_size, radius: radius}]
end
```

`World.populate(world, {0, 0})` takes integer cell coordinates and returns only new actors. Observation stays read-only. Call populate explicitly on exploration. Keep each slot string stable within its cell and placement. The world, cell, placement key and slot determine the ID. Each creation commits independently. Retrying after a partial run preserves existing actors and leaves removed groves gone.

## Follow Ada across cell boundaries

```elixir
{:ok, view} = World.watch(world, as: ada, radius: 32, fields: [:x, :y, :variant])
Map.values(view.rows)   # Initial public rows
```

[Woodland.Sight](../examples/woodland/sight.ex) caps the requested radius at Ada's sight of six tiles. Every registered sensor contributes a cap. A visibility policy can further filter individual actors.

Keep the view in the trusted process that opened it. Route incoming EntiaDB messages through `World.handle_watch/2`. Here `send_changes/1` represents your client transport.

```elixir
def handle_info(message, %{view: view} = state) do
  case World.handle_watch(view, message) do
    {:ok, next, changes} ->
      send_changes(changes)
      {:noreply, %{state | view: next}}

    :ignore -> {:noreply, state}
    {:error, reason} -> {:stop, reason, state}
  end
end
```

Changes are `{:entered, row}`, `{:changed, address, row}` and `{:left, address}`. A changed row replaces the previous public row. Keep the returned view even when the change list is empty. Call `World.unwatch(view)` when done.

The caller owns the subscriptions to Ada and her nearby cells. Moving keeps overlapping subscriptions. A slow reader can receive a resync, which rebuilds the view. Multiple commits can collapse into one update. Only forward public rows and changes to clients. Use `World.observe/2` for a single snapshot.

Run [the moving view benchmark](../bench/watch.exs) with `mix run bench/watch.exs 500`. It opens all 500 views before moving anyone. Each scout follows a separate route. The benchmark checks the three changes and private field filtering, then closes each view on the backend. A dense crowd in one cell exercises a different workload.

## Add a recipe without editing the world

```elixir
defmodule Woodland.Recipe do
  use EntiaWorld.Catalog, kind: :recipe, pack: Woodland.Herbs, key: "tonic"
  def ingredients, do: [:mint, :water]
end

{:ok, recipe} = World.lookup(world, :recipe, "tonic")
[:mint, :water] = recipe.ingredients()
```

The world opts into `Woodland.Herbs`. Discovery reads compiled implementations when the world opens. You can also register entries directly with `entry :recipe, "bread", Bakery.Bread, order: 10`. `World.catalog(world, :recipe)` sorts by order, then string key. The default order is 100. Only worlds with catalogs allocate a compressed ETS index.

## Keep a scene and notify observers

```elixir
# Inside Ranger's walk handler
ctx
|> set(:x, x)
|> capture([:variant, :x, :y])
|> emit(:walked, id: ctx.id, x: x)
```

`World.scene(world, revision)` retrieves the actor's final public fields and artwork saved in that commit. The example captures every walk for demonstration. Choose meaningful moments such as a victory or a trade for long-running worlds. Each capture adds a history record.

```elixir
defmodule MyRealm.Activity do
  require Logger
  use EntiaWorld.Subscriber, topics: [:walked]

  @impl true
  def handle_event(:walked, fields, meta) do
    Logger.info("Walked to #{fields.x} at revision #{meta.revision}")
  end
end
```

Register `subscriber MyRealm.Activity` in your world or extension. The callback runs synchronously after a successful commit and receives `world`, `source` and `revision` in its metadata. Keep it quick. A failing callback is logged and the commit stands. Use `deliver` inside the transition for work that needs durable delivery.

## Repair through normal commands

`World.recover(world, 50)` asks registered checks for up to 50 repair commands in total. [RestoreSight](../examples/woodland/restore_sight.ex) scans a bounded sample and proposes `:restore_sight` for rangers with zero sight. The command authorizes `:recovery` and checks the current state again. Scans run only when requested. Each plugin is responsible for bounding its own reads.
