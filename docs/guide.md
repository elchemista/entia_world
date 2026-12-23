# EntiaWorld developer guide

[Back to the duel](../README.md) · [Actor lifecycle](#make-the-cost-follow-the-action) · [Spatial queries](#load-the-streets-players-visit) · [Benchmarks](#local-benchmark-with-500-agents)

## Install in your own game

Add EntiaWorld to `deps/0` in `mix.exs` and run `mix deps.get`. Building the native engine requires Elixir 1.20+, a compatible Erlang/OTP, Rust 1.91+, Cargo, and a native linker.

```elixir
{:entia_world, github: "elchemista/entia_world", branch: "main"}
```

## Check a local checkout

Run `mix deps.get` and `mix precommit` in the EntiaWorld repository. The alias checks formatting, treats compiler warnings as errors, runs the game and engine tests, then runs `mix credo --strict` and `mix dialyzer`. The first Dialyzer run builds a local type lookup table. Both tools are development and test dependencies.

## From the duel to the API

The [Crypt world](../examples/crypt/crypt.ex) declares three actor types. In the [runnable duel](../examples/crypt.exs), each call to `World.create_actor/3` takes a unique integer or string `id` for that type and returns `{:ok, actor}`. Pass `Actor.address(skeleton)` as the target so the knight can send a hit even if the skeleton has no worker.

A successful `Actor.command/3` commits the knight's action. The skeleton handles the hit separately. The demo subscribes to the skeleton's health before striking and waits for the change before spawning the shrine. It also watches the knight's experience to confirm the reward arrived.

## Let an agent preview an attack

Before the first strike, an agent controlling the knight can look for targets and check how much stamina it would spend.

```elixir
{:ok, [skeleton]} = World.observe(world, as: knight, type: :skeleton, radius: 5, fields: [:hp])
%{strike: _} = Actor.actions(knight)
{:ok, preview} = Actor.simulate(knight, :strike, target: Actor.address(skeleton))

preview.changes.stamina  # 4
knight.state.stamina     # 5
```

The preview runs the knight’s rules without spending stamina or sending the hit. The skeleton checks its surroundings when it actually receives a hit, so the preview cannot predict the final damage.

## Working with a running world

The [Ironvale example](../examples/forge.exs) lets two players compete for the last ingot. Run `mix run examples/forge.exs` to see who gets the sword after the world reopens.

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

## Build a world from extensions

[Build a woodland adventure](content.md) with variants, artwork, gear, contextual missions, generated cells and a moving view. The same extension can also register catalogs, event subscribers and recovery checks.

[Realm.Trade](../examples/realm/trade.ex) bundles the empire and market. Add it to a world with one declaration. The compiler gathers the abilities, traits, commands, missions, effects and laws from those actors.

```elixir
# Realm.Trade
use EntiaWorld.Extension
actor Realm.Empire
actor Realm.Market

# Realm
use EntiaWorld.World
space :cartesian, cell_size: 16
extension Realm.Trade
ruleset :training, allow: [:empire], laws: [{Realm.GoldLimit, max: 10}]
```

Extensions can include other extensions. They expand in declaration order. Duplicate extensions, actor types, fields, commands, missions or ruleset names fail compilation. The world explicitly selects its extensions at build time. You can spawn individual actors while the game runs.

### Give an empire a permanent worker

[Realm.Empire](../examples/realm/empire.ex) monitors the processes connected to it. In a Phoenix app, each LiveView calls `:join` once on connection. When the tab disappears, the empire handles `:DOWN` and drops that monitor.

```elixir
# Inside the empire
runtime :resident

def handle_activate(_state, _ctx), do: %{}

def handle_call(:join, {pid, _}, sessions) do
  sessions = Map.put_new_lazy(sessions, pid, fn -> Process.monitor(pid) end)
  {:reply, :ok, sessions}
end

def handle_call(:sessions, _, sessions), do: {:reply, map_size(sessions), sessions}

def handle_info({:DOWN, ref, :process, pid, _}, ctx) do
  if ctx.local[pid] == ref, do: local(ctx, Map.delete(ctx.local, pid)), else: ctx
end
```

```elixir
# From a connected process
Actor.call(empire, :join)
GenServer.call(Actor.via(empire), :sessions)
Actor.send(empire, :tribute, gold: 15)
```

- `Actor.call/2` activates the worker if needed. The local `handle_call/3` callback receives only the request, caller and local state. Keep session PIDs and monitor references here. Gameplay writes use `Actor.command/4` or durable messages.
- `Actor.via(world, {:empire, player_id})` addresses the current worker without fetching a snapshot. Direct OTP calls require an active worker. `Actor.whereis/2` returns its current PID or `nil`.
- The OTP name follows worker replacements while the world is open. Local state is lost on restart. Monitor the PID and rejoin after a crash. After closing and reopening a world, resolve the name with the new world handle.
- A resident hibernates even if its idle callback requests passivation. `Actor.deactivate/1` returns `{:error, :resident}`. Use `World.remove_actor/2` only for permanent deletion. Closing the world releases its workers and preserves the actors.

### Find capabilities and resolve effects

The [treasury ability](../examples/realm/treasury.ex) adds the `:trader` trait. The [market](../examples/realm/market.ex) declares `trait :tradable` directly. Use either kind of trait in `World.find/2`, `World.nearby/3`, `World.children/3` or `World.observe/2`. Combine it with `type:` to narrow the results.

```elixir
Actor.has_trait?(empire, :trader)
World.types_with(world, :tradable)
World.nearby(world, {14, 0}, radius: 5, trait: :tradable)
```

```elixir
# Realm.Prosperity
use EntiaWorld.Effect
targets [:empire]
modifier :gold, :add, 4

# Realm.Market
field :reach, :integer, min: 0, max: 20, default: 5
emits Realm.Prosperity, radius: :reach

# Realm.Treasury
reacts_to Realm.Prosperity, with: :market_bonus

def handle_command(:collect, %{gold: amount}, ctx) when amount > 0 do
  ctx |> set(:gold, ctx.state.gold + amount) |> apply_effects()
end

def market_bonus(effect, ctx) do
  set(ctx, :gold, EntiaWorld.Effect.modify([effect], :gold, ctx.state.gold))
end
```

When a collection command calls `apply_effects(ctx)`, the engine uses the proposed position and runs matching callbacks. A callback can return a transition or reject it. A simple `reacts_to :signal` remains query-only. Use `World.effects(actor)` and `EntiaWorld.Effect.modify(effects, stat, base)` to calculate temporary stats without storing a modified base value.

Dynamic radii use the numeric field’s `max` to bound the spatial search and the source’s current value for the exact distance check. Fixed numeric radii still work. Effects run in ascending `priority` order, then by source address and name. Modifiers support `:add`, `:multiply` and `:set`. Within each effect, modifiers run in declaration order.

### Select the rules for one world

Open a new training world with `EntiaWorld.create(Realm, ruleset: :training)`. Only empires can spawn here. The [gold limit](../examples/realm/gold_limit.ex) caps the balance at ten. Another instance can use the default rules and all registered actor types.

```elixir
use EntiaWorld.Law, requires: [:gold]

def apply(ctx, opts), do: set(ctx, :gold, min(ctx.state.gold, opts[:max]))
```

Actor laws run first, followed by ability laws, world laws and the chosen ruleset’s laws. Each optional `apply/2` transforms the proposal. The engine recomputes changes and checks the final state with `validate/2` before committing. A rejection cancels the proposed state and outgoing messages. Simulation follows the same steps. Laws must be pure because conflicts may trigger retries.

EntiaDB stores the selected ruleset name. Reopening without the option restores it. Supplying a different name returns `{:error, :world_options_mismatch}`. Bump the world version when changing an existing profile’s declarations. Worlds saved before rulesets use the default rules.

## Make the cost follow the action

**An actor can exist without a running process.** Choose how each type lives.

| Runtime | Example | What stays active |
| --- | --- | --- |
| `runtime :passive` | A lighthouse emitting a signal | The database record and spatial index. No dedicated PID. |
| `runtime :resident, idle_timeout: 600_000` | A kingdom that lives without its player | One worker from start to stop. After ten minutes without work it hibernates with an empty heap. Lease renewals do not count as work. |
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

The [benchmark](../bench/world.exs) runs 500 simulated agents with 32 concurrent requests, 512 private history entries per agent, radius 5, a 32-result limit, and 25 ms buffered persistence. The table shows the median p99 across three alternating local runs. Timing excludes synchronization between phases. The workload runs inside the BEAM and excludes network and rendering costs. The memory comparison covers ETS tables only. This measures a specific simulation workload and does not establish a concurrent player limit.

</details>

## Build new mechanics out of existing ones

| Mechanic | EntiaWorld API |
| --- | --- |
| Share movement between players and NPCs | `use EntiaWorld.Ability, requires: [:energy]` lets a module contribute fields, commands, traits, missions, effects and laws. Configure it with `ability Movement, speed: 2` and read `ctx.opts[:speed]`. |
| Enforce a rule across the realm | `law MyLaw` runs `validate(ctx, opts)` before commit. Compare `ctx.before`, `ctx.state`, and `ctx.changes`. Return `:ok` or `{:error, reason}`. |
| Model guild membership | `belongs_to :guild` creates `guild_id` and an indexed group. Pair it with `has_many :player` and query `World.children(guild, :player)`. Members retain independent leases. |
| Run a mission while a player is away | `mission :work, MyMission` registers `start/2` and `handle_event/3`. Save progress with `phase(ctx, :returning, after: 500, data: data)` and finish with `complete(ctx)`. Each actor has one active mission slot. |
| Discover nearby effects | Declare `emits :signal, radius: 10` and `reacts_to :signal`. `World.effects(actor)` returns matching sources. Your game chooses the reaction. |
| Offer actions to players and agents | Implement `authorize/3`, then call `Actor.actions(actor, principal)` and `Actor.missions(actor, principal)`. Derive the principal and observer identity from the authenticated session. |

### Answer common questions without scanning the world

These modules derive fast answers from committed records. One process owns each index. Any process can read it.

| Question | Module |
| --- | --- |
| Which systems, houses or caravans are in view? | `EntiaWorld.Families` keeps the place of every group of bodies. It loads the bodies when somebody looks and lets them go after a quiet minute. |
| What does one map cell show to its viewers? | `EntiaWorld.CellView` shares one process per open cell and sends only what changed. |
| When will the caravan pass the watchtower? | `EntiaWorld.Passage` gives the entry and exit instants of a route through a circle. Schedule those two and compute nothing in between. |
| What does this kingdom own? | `EntiaWorld.Holdings` keeps an actor's records in memory. It computes a total once per change. |
| Who is in this harbour, or headed for it? | `EntiaWorld.Directory` lists a row under every key you look for: harbour, owner, target. |
| Which routes cross this storm? | `EntiaWorld.Pyramid` lists short routes in small cells and long ones in large cells. A search depends on the size of the storm, not on the number of routes. |
| Which part of this screen has to be computed again? | `EntiaWorld.Tracked` remembers which record types each part read. |

An index finds candidates. A command reads the records again in its transaction before it relies on them.

### Call an actor like a function, and let its event move the next one

`action` writes a command where the state lives and gives it a name to call. `on` says what an actor does when something happens to another.

```elixir
defmodule Realm.Ship do
  use EntiaWorld.Actor, type: :ship
  field :port, :id

  action dock(%{port: port}, ctx), params: [port: :id] do
    ctx |> set(:port, port) |> emit(:docked, port: port)
  end
end

defmodule Realm.Port do
  use EntiaWorld.Actor, type: :port
  field :visits, :integer, default: 0
  on :docked, run: :welcome, at: :port

  action welcome(_, ctx), do: set(ctx, :visits, ctx.state.visits + 1)
end

Realm.Ship.dock(ship, %{port: 7}, as: player)
```

The ship does not know the port. The welcome is a durable message, done once in the process of the port. Add `now: true` to `on` when both must change in one commit: a refusal of the port then refuses the docking. `Realm.Ship.dock!(record, params)` is for server code that has checked who asks. It joins the transaction it is called in.

See [the module](../lib/entia_world/action.ex) and [its tests](../test/action_test.exs).

### Finish a siege while everybody sleeps

`EntiaWorld.Deadlines` stores work for an instant as one of your own Ecto records, together with a message for the actor that will settle it. Effects, new status and acknowledgement are one commit, so the work happens once, also after a crash. When it is refused, its effects are undone and your `retry/2` chooses the delay or gives up.

```elixir
# Start the sleeping actors that receive work, after their supervisor.
{EntiaWorld.Inboxes, fn -> [{world, :fort}] end}
```

An action stores one with `set_deadline(ctx, record)`, and the actor that settles it says so with `settles Realm.Siege`. See the [dish](../examples/tavern/dish.ex) and the [kitchen](../examples/tavern/kitchen.ex) of the tavern, and the [tests](../test/deadlines_test.exs).

### Run an inn

The [tavern](../examples/tavern.exs) has no map and no battles: guests, a cat, chairs and a kitchen. `mix run examples/tavern.exs` shows them together.

- [Guests](../examples/tavern/guest.ex) and the [cat](../examples/tavern/cat.ex) share one [ability to sit](../examples/tavern/sitting.ex).
- A [chair](../examples/tavern/chair.ex) hears who sits down. When it is taken, the newcomer stays standing.
- The kitchen hears the orders and serves each dish at its time, also after the inn was closed.
- The [room](../examples/tavern/room.ex) finds who sits at a table and writes again only the part of the board that changed.

For a longer example, [send 500 workers to one shared resource](../examples/mining.exs) with `mix run examples/mining.exs 500`. Follow the [mission phases](../examples/mining/expedition.ex), [shared resource](../examples/mining/asteroid.ex), and [capacity law](../examples/mining/capacity.ex). The demo checks every delivery and the final resource total.

<details>
<summary>Persistence, retries, and trusted APIs</summary>

- The default is `:durable` persistence with a write-ahead log. `persistence: {:buffered, 25}` batches disk writes and can lose recent changes on an abrupt shutdown.
- The runtime usually patches only changed fields. Keep external effects out of callbacks and use idempotency keys for outside services.
- Conflicts run again with a growing delay. A command allows two retries, `World.transaction/3`, `Actor.atomic/3` and `Actor.transaction/4` fifteen. Pass `retries:` to change it. An actor coordinating a transaction serves other work between attempts, so two actors can change each other.
- An exception in a handler reaches the caller as `{:error, {:actor_exit, reason}}`. The process, its local state and the other actors keep running. A durable message that raises is tried three times. Later mail waits for it, to keep the order.
- Work that a handler rejects, or that raised three times, is recorded in `ew_failure` and acknowledged. Removing an actor cancels its pending mail and reserves its identity against accidental reuse.
- Increase the actor version and implement `migrate(old_version, state)` for schema changes. Use strings for dynamic values and atoms defined in code for names.
- The demo uses trusted local callers. Keep `Actor.send/4`, `Actor.event/4`, raw snapshots, and subscriptions behind your server’s authorization boundary. Validate client input and bind commands to the authenticated player.

</details>

[Runtime source](../lib/entia_world/runtime.ex) · [Crash recovery tests](../test/entia_world_test.exs) · [Cell cache tests](../test/projection_test.exs) · [Architecture notes in Italian](architettura.md)
