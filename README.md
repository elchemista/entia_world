# EntiaWorld

**A persistent world engine for MMORPGs, strategy games, and AI agents, built with Elixir/OTP and Rust.**

Write the rules for a player, a city, or a dragon in Elixir. OTP runs each actor when it has work to do. [EntiaDB](https://github.com/elchemista/entia_db), the embedded Rust database, keeps its state, location, and pending messages between sessions.

[**Run Ironvale in Livebook →**](https://livebook.dev/run?url=https%3A%2F%2Fgithub.com%2Felchemista%2Fentia_world%2Fblob%2Fmain%2Flivebooks%2Fironvale.livemd) · [Notebook source](livebooks/ironvale.livemd) · [500-agent benchmark](#local-benchmark-with-500-agents)

## Add and remove actors while the game is running

`actor Ironvale.Forge` declares a **type**. Call `World.create_actor/3` with that type and a new ID to add **one forge** to the running world. You can open a second forge for a festival and remove it later while players stay online.

[Actor API at a glance](#actor-api-at-a-glance) · [Adding a new type](#adding-a-new-type) · [Install in your own game](#install-in-your-own-game)

### 1. Open a world once at server startup

From this repository, run `mix deps.get` and `iex -S mix`. Paste the following blocks in order. The first two lines load the [player](examples/forge/player.ex) and [forge](examples/forge/forge.ex) definitions included in the repository.

```elixir
Code.require_file("examples/forge/player.ex")
Code.require_file("examples/forge/forge.ex")
alias EntiaWorld.{Actor, World}

defmodule Ironvale.Realm do
  use EntiaWorld.World
  space :cartesian, cell_size: 16

  actor Ironvale.Player
  actor Ironvale.Forge  # Declare this once, even if the town has 100 forges.
end

# Use a fresh world ID for this demo. Keep a stable ID in your game.
id = Base.encode16(:crypto.strong_rand_bytes(8))
{:ok, world} = EntiaWorld.create(Ironvale.Realm, id: id, projection: [:x, :y, :iron])

# Both types are available. The map is still empty.
{:ok, []} = World.find(world)
```

### 2. Spawn actors in the running world

Keep the `world` handle. Call `World.create_actor/3` whenever a character joins for the first time, a building opens, or an NPC spawns.

```elixir
{:ok, ash} = World.create_actor(world, Ironvale.Player, id: "Ash", x: 15, y: 0)

{:ok, town} =
  World.create_actor(world, Ironvale.Forge, id: "town", x: 16, y: 0, iron: 10)

# The festival starts while Ash is online.
{:ok, festival} =
  World.create_actor(world, Ironvale.Forge, id: "festival", x: 14, y: 0, iron: 2)
```

`Ironvale.Forge` is the **type**. `{:forge, "festival"}` is the **address** of one persistent actor in this world. Its **PID** is temporary. You can issue commands without knowing that PID.

### 3. Use the forge, then stop its process

```elixir
# The forge exists in EntiaDB before it needs a worker.
nil = Actor.whereis(festival)

# A command starts the worker and spends one of the two ingots.
:ok = Actor.command(festival, :craft, player_id: ash.id)

# Stop just the worker. The forge stays on the map.
:ok = Actor.deactivate(festival)
nil = Actor.whereis(festival)

# Look it up by address and use it again. The worker starts automatically.
{:ok, saved} = World.get(world, {:forge, "festival"})
1 = saved.state.iron
:ok = Actor.command(saved, :craft, player_id: ash.id)
{:error, :out_of_iron} = Actor.command(saved, :craft, player_id: ash.id)
```

An actor returned by `World.get/2` is a snapshot. Commands read the latest state. Use `Actor.reload/1` to see the result in your own process. On-demand workers also stop automatically after their idle timeout.

### 4. Remove one forge when the festival ends

```elixir
:ok = World.remove_actor(world, {:forge, "festival"})
{:error, :not_found} = World.get(world, {:forge, "festival"})

# The town forge is still open with all ten ingots.
{:ok, current} = Actor.reload(town)
10 = current.state.iron
```

**Removal is permanent.** It cancels the removed actor’s pending mail and reserves its ID. Give next year’s festival forge a new ID. If Ash logs out, keep the player record. On the next login, use `World.get(world, {:player, "Ash"})`.

### 5. See what Ash can see

Ash and the town forge are one step apart, on opposite sides of a cell boundary. Only the town forge remains.

```elixir
{:ok, [%{type: :forge, id: "town", iron: 10}]} =
  World.observe(world, as: ash, type: :forge, radius: 2, fields: [:iron])

nil = Actor.whereis(town)
[{1, 0}] = World.cached_cells(world)
```

EntiaDB finds the candidate cells. EntiaWorld checks the exact distance and projects the requested public fields. The forge stays asleep. Other observers can reuse the same compressed ETS table.

### 6. Preview a command before spending anything

An AI planner, a UI preview, and a live player can use the same command. A preview runs the game rules without committing the changes or sending the sword.

```elixir
%{craft: [params: [player_id: :id]]} = Actor.actions(town)
{:ok, preview} = Actor.simulate(town, :craft, player_id: ash.id)
%{iron: 9} = preview.changes

{:ok, untouched} = Actor.reload(town)
10 = untouched.state.iron

# Close the whole world only when you're done with the demo.
:ok = EntiaWorld.close(world)
```

To resume later, pass the same module, database path, and world ID to `EntiaWorld.create/2`. Retrieve existing actors by address. Each realm has its own EntiaDB namespace, so different realms can reuse actor IDs and coordinates.

## Actor API at a glance

| What you want to do | What to call |
| --- | --- |
| Spawn another forge during play | `World.create_actor(world, Ironvale.Forge, id: "port", x: 30, y: 5)` |
| Find an existing forge | `World.get(world, {:forge, "town"})` |
| Send a crafting order | `Actor.command(town, :craft, player_id: ash.id)` |
| List up to 20 forges | `World.find(world, type: :forge, limit: 20)` |
| Release the worker and keep the actor | `Actor.deactivate(town)` |
| Wake the worker explicitly | `Actor.activate(town)` |
| Permanently remove one forge | `World.remove_actor(world, {:forge, "festival"})` |

## Adding a new type

**Can I introduce pirates without reopening the world?** Only if `Ironvale.Pirate` is already declared. EntiaWorld compiles the list of types into the realm module. An undeclared module returns `{:error, :unknown_actor}`.

1. Define `Ironvale.Pirate` with `use EntiaWorld.Actor, type: :pirate` and the fields and commands it needs.
2. Add the new type to the realm and compile the updated modules.

```diff
 defmodule Ironvale.Realm do
   use EntiaWorld.World
   space :cartesian, cell_size: 16
   actor Ironvale.Player
   actor Ironvale.Forge
+  actor Ironvale.Pirate
 end
```

3. Reopen the same world with the updated code. Spawn pirates during play with `World.create_actor(world, Ironvale.Pirate, id: 7)`, supplying any required fields.

To retire a type, stop spawning it and remove its instances as needed. Keep its declaration in the realm. Dropping a previously saved type causes startup to return `{:error, {:missing_actor, type}}`.

## Two players. One last ingot.

Ash and Kit both click **Craft** at the same forge. The winner logs out. The world shuts down with the sword still due for delivery. Who gets it when the world comes back?

The [forge](examples/forge/forge.ex) from the walkthrough implements crafting in two clauses.

```elixir
defmodule Ironvale.Forge do
  use EntiaWorld.Actor, type: :forge

  field :x, :integer, required: true
  field :y, :integer, required: true
  field :iron, :integer, default: 1, min: 0
  command :craft, params: [player_id: :id]

  @impl true
  def handle_command(:craft, _, %{state: %{iron: 0}}), do: {:error, :out_of_iron}

  def handle_command(:craft, %{player_id: id}, ctx) do
    ctx
    |> set(:iron, ctx.state.iron - 1)
    |> deliver({:player, id}, :sword_ready, %{item: "Dawnblade"}, after: 2_000)
  end
end
```

The forge processes the two orders in sequence. **Spending the ingot and queuing the sword happen in one commit.** The delivery is addressed to the player’s persistent ID. When it comes due, EntiaWorld wakes the player actor, adds the sword to its inventory, and acknowledges the message in a second commit.

Run the [forge demo](examples/forge.exs) from a checkout. It races both orders, closes the world, reopens it, and checks both inventories.

```sh
mix deps.get
mix run examples/forge.exs
```

```text
Kit claimed the last ingot. Ash got :out_of_iron.
Closing the world with one delivery pending.
World reopened. Kit received Dawnblade. One sword, zero pending deliveries.
```

Either player can win. The demo checks that exactly one sword exists.

**Try it with 12 players.** Open the [interactive notebook](livebooks/ironvale.livemd) and choose **Evaluate all**. Change the number of players, iron supply, and sight radius. The map shows who received a sword, who was visible, and which cells entered ETS. Each round closes and reopens its own temporary database.

```sh
livebook server livebooks/ironvale.livemd
```

## What you can build

| World | Give each actor a job |
| --- | --- |
| **MMORPG** | A boss wakes for a raid. A forge takes orders. A guild vault serializes withdrawals from a shared stash. |
| **Persistent strategy game** | A city dispatches a convoy. The convoy sleeps between waypoints, then delivers supplies while its owner is offline. |
| **AI sandbox** | A scout observes nearby targets, inspects permitted actions, and previews the cost of a move before committing. |
| **Player economy** | A market accepts bids from other actors and settles an auction at its deadline, even when the seller is away. |
| **City simulation** | A station serves arriving trains. Buildings stay on the map without a process each. Agents query just the blocks around them. |

EntiaWorld runs the simulation on the server. Bring your own client, network transport, and authentication. The same world can serve a Phoenix app, a game client, or a headless simulation.

## Install in your own game

Add EntiaWorld to `deps/0` in `mix.exs` and run `mix deps.get`. Building the native engine requires Elixir 1.20+, a compatible Erlang/OTP, Rust 1.91+, Cargo, and a native linker.

```elixir
{:entia_world, github: "elchemista/entia_world", branch: "main"}
```

### Give the player a mailbox

A [player](examples/forge/player.ex) owns its inventory. The forge can send a sword without ever reading or writing that inventory.

```elixir
defmodule Ironvale.Player do
  use EntiaWorld.Actor, type: :player

  field :x, :integer, required: true
  field :y, :integer, required: true
  field :inventory, :list, default: [], public: false

  @impl true
  def handle_message(:sword_ready, %{item: sword}, %{from: {:forge, _}} = ctx) do
    set(ctx, :inventory, [sword | ctx.state.inventory])
  end
end
```

## Make the cost follow the action

**An actor can exist without a running process.** Choose how each type lives.

| Runtime | Example | What stays active |
| --- | --- | --- |
| `runtime :passive` | A lighthouse emitting a signal | The database record and spatial index. No dedicated PID. |
| `runtime :on_demand, idle_timeout: 5_000` | A merchant trading with players | One worker while busy. It stops after five idle seconds. A command or due message wakes it again. |
| `runtime :resident` | A faction coordinating its members | A supervised process that starts when the realm opens and hibernates between bursts of activity. |

On each node, the Elixir Registry resolves active actors by address. An EntiaDB lease protects writes. If a worker dies before acknowledging a durable message, another worker can claim it and resume from committed state. Ordinary OTP messages handled by `handle_info/2` are local and transient.

### Load the streets players visit

The display cache starts empty. `World.observe/2` opens a shared, compressed EntiaDB projection only for nonempty cells it needs. By default, it keeps up to **32 cells** and periodically releases cells idle for at least **30 seconds**. Tune `cache_cells` and `cache_idle` per world. Set `projection: nil` to disable caching.

- **Rendering** — Choose fields with `projection: [:x, :y, :iron]`. Cached rows may lag behind a commit. `World.sync_projection/1` waits for currently open projections.
- **Game decisions** — Read current records with `World.get/2` or `World.nearby/3`. Pass `fresh: true` to bypass the display cache on an observation. A radius query covers up to 256 candidate cells and 1,000 results. Different cells may reflect different revisions.
- **Fog of war** — Define `visibility MyPolicy` and implement `visible?(viewer, candidate)`. Custom policies use authoritative records before field projection. Mark private fields with `public: false`.
- **Live updates** — Take a cell snapshot with `World.snapshot(world, at: {x, y}, fields: [:x, :y])`. Pass the same options and `since: revision` to `World.subscribe/2`. Acknowledge updates with `EntiaDB.demand(sub)`. The default window is 128 messages. Start from a new snapshot on `:resync_required`.

### Local benchmark with 500 agents

| p99 latency | Direct reads | Shared cell cache |
| --- | ---: | ---: |
| First observation | 11.96 ms | 5.48 ms |
| Read and move | 4.54 ms | 5.69 ms |
| Observation after movement | 7.07 ms | **0.71 ms** |

In a separate run with **10,000 additional objects outside the viewport**, ten cached cells and their directory used **126 KiB** of ETS memory. A compressed projection of the entire world with the same fields used **1.86 MiB**. That is a **93% reduction in ETS table memory**. The movement row shows the cost of maintaining the views.

<details>
<summary>Reproduce the measurements</summary>

```sh
mix run bench/world.exs 500
EW_CACHE=off mix run bench/world.exs 500
mix run bench/world.exs 500 10000
```

The [benchmark](bench/world.exs) runs 500 simulated agents with 32 concurrent requests, 512 private history entries per agent, radius 5, a 32-result limit, and 25 ms buffered persistence. The table shows the median p99 across three alternating local runs. Timing excludes synchronization between phases. The workload runs inside the BEAM and excludes network and rendering costs. The memory comparison covers ETS tables only. This measures a specific simulation workload and does not establish a concurrent player limit.

</details>

## Build new mechanics out of existing ones

| Mechanic | EntiaWorld API |
| --- | --- |
| Share movement between players and NPCs | `use EntiaWorld.Ability, requires: [:energy]` lets a module contribute fields, commands, and laws. Configure it with `ability Movement, speed: 2` and read `ctx.opts[:speed]`. |
| Enforce a rule across the realm | `law MyLaw` runs `validate(ctx, opts)` before commit. Compare `ctx.before`, `ctx.state`, and `ctx.changes`. Return `:ok` or `{:error, reason}`. |
| Model guild membership | `belongs_to :guild` creates `guild_id` and an indexed group. Pair it with `has_many :player` and query `World.children(guild, :player)`. Members retain independent leases. |
| Run a mission while a player is away | `mission :work, MyMission` registers `start/2` and `handle_event/3`. Save progress with `phase(ctx, :returning, after: 500, data: data)` and finish with `complete(ctx)`. Each actor has one active mission slot. |
| Discover nearby effects | Declare `emits :signal, radius: 10` and `reacts_to :signal`. `World.effects(actor)` returns matching sources. Your game chooses the reaction. |
| Offer actions to players and agents | Implement `authorize/3`, then call `Actor.actions(actor, principal)` and `Actor.missions(actor, principal)`. Derive the principal and observer identity from the authenticated session. |

For a longer example, [send 500 workers to one shared resource](examples/mining.exs) with `mix run examples/mining.exs 500`. Follow the [mission phases](examples/mining/expedition.ex), [shared resource](examples/mining/asteroid.ex), and [capacity law](examples/mining/capacity.ex). The demo checks every delivery and the final resource total.

<details>
<summary>Persistence, retries, and trusted APIs</summary>

- The default is `:durable` persistence with a write-ahead log. `persistence: {:buffered, 25}` batches disk writes and can lose recent changes on an abrupt shutdown.
- The runtime usually patches only changed fields. A revision conflict allows two retries. Keep external effects out of callbacks and use idempotency keys for outside services.
- A handler that explicitly rejects durable work records the failure in `ew_failure` and acknowledges the message. Removing an actor cancels its pending mail and reserves its identity against accidental reuse.
- Increase the actor version and implement `migrate(old_version, state)` for schema changes. Use strings for dynamic values and atoms defined in code for names.
- The demo uses trusted local callers. Keep `Actor.send/4`, `Actor.event/4`, raw snapshots, and subscriptions behind your server’s authorization boundary. Validate client input and bind commands to the authenticated player.

</details>

[Runtime source](lib/entia_world/runtime.ex) · [Crash recovery tests](test/entia_world_test.exs) · [Cell cache tests](test/projection_test.exs) · [Architecture notes in Italian](docs/architettura.md)
