# EntiaWorld

[![CI](https://github.com/elchemista/entia_world/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/elchemista/entia_world/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Elixir: 1.20+](https://img.shields.io/badge/Elixir-1.20%2B-4B275F?logo=elixir)](mix.exs)
[![Rust: 1.91+](https://img.shields.io/badge/Rust-1.91%2B-B7410E?logo=rust)](docs/guide.md#install-in-your-own-game)
[![Credo: strict](https://img.shields.io/badge/Credo-strict-4B275F)](docs/guide.md#check-a-local-checkout)
[![Dialyzer: type analysis](https://img.shields.io/badge/Dialyzer-type%20analysis-4B275F)](docs/guide.md#check-a-local-checkout)

![A knight, a skeletal figure, and a glowing shrine in a stone crypt](docs/assets/entia-world-banner.webp)

**A persistent actor engine for MMORPGs, strategy games, and AI simulations.** Elixir/OTP runs the actors. [EntiaDB](https://github.com/elchemista/entia_db), an embedded Rust database, remembers where they are, what they own, and which messages are waiting.

## A knight enters a crypt

*Elixir pseudocode · [Run the full duel](examples/crypt.exs)*

```elixir
world = EntiaWorld.create(Crypt)
knight = World.create_actor(world, Knight, x: 14)
skeleton = World.create_actor(world, Skeleton, x: 15)

Actor.command(knight, :strike, target: skeleton)
# 8 damage. The skeleton drops from 20 HP to 12.

# Once the first hit lands, a shrine appears nearby.
shrine = World.create_actor(world, Shrine, x: 18)

Actor.command(knight, :strike, target: skeleton)
# 8 damage + 4 holy damage. The skeleton falls. The knight earns 10 XP.
```

Place the shrine at `x: 21` instead. The same two attacks leave the skeleton with **4 HP**.

### The knight spends stamina and sends a hit

```elixir
# Knight
command :strike

def handle_command(:strike, %{target: target}, ctx) do
  ctx
  |> set(:stamina, ctx.state.stamina - 1)
  |> deliver(target, :hit, damage: 8)
end
```

EntiaDB saves the stamina change and queues the hit in one commit. The [knight](examples/crypt/knight.ex) always deals 8 base damage. The skeleton decides how much damage it takes.

### The shrine lights up a five-tile radius

```elixir
# Shrine
runtime :passive
emits :holy_light, radius: 5, bonus: 4
```

The [skeleton](examples/crypt/skeleton.ex) stands at `x: 15`. The [shrine](examples/crypt/shrine.ex) at `x: 18` is three tiles away, in the next map cell. When the hit lands, `World.effects(ctx)` finds the light without starting a process for the shrine.

```elixir
# Skeleton
field :hp, :integer, default: 20
reacts_to :holy_light

def handle_message(:hit, %{damage: damage}, ctx) do
  {:ok, effects} = World.effects(ctx)
  bonus = Enum.sum_by(effects, fn effect -> effect.options[:bonus] end)
  hp = ctx.state.hp - damage - bonus

  if hp > 0 do
    set(ctx, :hp, hp)
  else
    ctx
    |> deliver(ctx.from, :victory, xp: 10)
    |> remove(:defeated)
  end
end
```

### The knight receives the reward

```elixir
# Knight
def handle_message(:victory, %{xp: xp}, ctx) do
  set(ctx, :xp, ctx.state.xp + xp)
end
```

## Spawn a wave while players are online

[Crypt](examples/crypt/crypt.ex) declares three **types** once with `actor Knight`, `actor Skeleton`, and `actor Shrine`. Create and remove individual actors whenever the game calls for it.

```elixir
# The next wave arrives.
for x <- 20..29, do: World.create_actor(world, Skeleton, x: x)

# The blessing ends. Remove the shrine and its aura.
World.remove_actor(world, Actor.address(shrine))

# The player logs out. Release the worker and keep the knight and XP.
Actor.deactivate(knight)
```

## One empire, two browser tabs, one OTP process

```elixir
# Empire
runtime :resident
ability Treasury

# Each tab joins the same process.
Actor.call(empire, :join)

# The last tab closes. The empire can still receive tribute.
Actor.send(empire, :tribute, gold: 15)
```

A resident hibernates between orders. If its process crashes, OTP starts a replacement. Reopen the world and every saved empire comes back online. Session monitors live only in the worker.

[Empire example](examples/realm.exs) · [Compose actors, laws and effects](docs/guide.md#build-a-world-from-extensions)

## One scout, two speeds

A grove appears the first time a player explores a cell. It slows anyone who reacts to shade, even while the grove has **no running process**.

```elixir
{:ok, [grove]} = World.populate(world, {0, 0})
{:ok, scout} = World.create_actor(world, Woodland.Ranger, id: "Ada", variant: :scout)

:ok = Actor.equip(scout, :boots)
:ok = Actor.use_item(scout, :tonic)
{:ok, 12.0} = Actor.stat(scout, :speed)    # (12 + 4) × 1.5 × 0.5 in the shade

{:ok, actions} = World.interactions(scout, grove)
# Gather herbs or inspect the grove. A UI and an AI agent can use the same menu.
:ok = Actor.start_mission(scout, :gather, target: Actor.address(grove))

# After gathering, step outside the grove.
:ok = Actor.command(scout, :walk, x: 16)
{:ok, 24.0} = Actor.stat(scout, :speed)
```

The [scout variant](examples/woodland/ranger.ex) defines its starting gear and sprite together. Fetch `World.assets(world)` once, then use `World.watch` to follow the scout and send only visible changes to the client.

Run `mix run examples/woodland.exs` or [build a content pack](docs/content.md).

## Try it

Run the duel twice from a checkout. Only the shrine’s position changes.

```sh
mix run examples/crypt.exs      # Three tiles away. The knight earns 10 XP.
mix run examples/crypt.exs 21   # Six tiles away. The skeleton survives.
```

- **Empires** · Run `mix run examples/realm.exs`. A passive market adds four gold to a resident empire’s treasury.
- **A tavern** · Run `mix run examples/tavern.exs`. Guests and a cat compete for chairs, and the stew is served on time even if the inn closes meanwhile.
- **Crafting** · [Open Ironvale in Livebook](https://livebook.dev/run?url=https%3A%2F%2Fgithub.com%2Felchemista%2Fentia_world%2Fblob%2Fmain%2Flivebooks%2Fironvale.livemd). Race for the last ingot, close the world, then reopen it to see who receives the sword.
- **Autonomous missions** · [Send 500 fleets to one asteroid](examples/mining.exs). Each fleet mines, returns, and unloads while its owner is offline.
- **AI agents** · [Inspect available actions, preview commands, and observe nearby actors](docs/guide.md#let-an-agent-preview-an-attack).

[Install EntiaWorld](docs/guide.md#install-in-your-own-game) · [Developer guide](docs/guide.md) · [500-agent benchmark](docs/guide.md#local-benchmark-with-500-agents) · [Notebook source](livebooks/ironvale.livemd)

## License

EntiaWorld is licensed under the [MIT License](LICENSE).
