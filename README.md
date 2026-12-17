# EntiaWorld

EntiaWorld è un motore Elixir per giochi, simulazioni e agenti. OTP esegue il comportamento degli attori. [EntiaDB](https://github.com/elchemista/entia_db) gestisce in Rust stato, indici spaziali, mailbox, scadenze e persistenza. Un mondo può continuare a evolversi senza client connessi.

## Un agente che si muove e invia messaggi

In un checkout locale esegui `mix deps.get` e `iex -S mix`. Per compilare il motore nativo servono Rust e Cargo. L'esempio usa un mondo nuovo a ogni esecuzione.

```elixir
defmodule Demo.Agent do
  use EntiaWorld.Actor, type: :agent, version: 1

  field :x, :integer, default: 0
  field :y, :integer, default: 0
  field :energy, :integer, default: 10, min: 0
  field :notes, :list, default: [], public: false

  command :walk, params: [dx: :integer]
  runtime :on_demand, idle_timeout: 5_000

  @impl true
  def handle_command(:walk, %{dx: dx}, ctx) do
    ctx
    |> set(:x, ctx.state.x + dx)
    |> set(:energy, ctx.state.energy - abs(dx))
    |> schedule(:rest, after: 10_000)
  end

  @impl true
  def handle_event(:rest, _, ctx), do: set(ctx, :energy, 10)

  @impl true
  def handle_message(:note, %{text: text}, ctx) do
    set(ctx, :notes, [text | ctx.state.notes])
  end
end

defmodule Demo.Park do
  use EntiaWorld.World, version: 1
  space :cartesian, dimensions: 2, cell_size: 16
  actor Demo.Agent
end
```

```elixir
alias EntiaWorld.{Actor, World}
id = Base.encode16(:crypto.strong_rand_bytes(8))
{:ok, world} = EntiaWorld.create(Demo.Park, id: id, projection: [:x, :y, :energy])
{:ok, a} = World.create_actor(world, Demo.Agent, id: 1)
{:ok, b} = World.create_actor(world, Demo.Agent, id: 2, x: 17)

nil = Actor.whereis(a)
{:ok, preview} = Actor.simulate(a, :walk, dx: 4)
6 = preview.state.energy
:ok = Actor.command(a, :walk, dx: 4)
{:ok, _revision} = Actor.send(b, :note, text: "Meet at the gate")

{:ok, rows} = World.observe(world, as: a, radius: 15, fields: [:x, :energy], limit: 20)
IO.inspect(rows)
IO.inspect(World.cached_cells(world))

:ok = EntiaWorld.close(world)
{:ok, reopened} = EntiaWorld.create(Demo.Park, id: id)
{:ok, current} = World.get(reopened, {:agent, 1})
4 = current.state.x
:ok = EntiaWorld.close(reopened)
```

`Actor.simulate/4` esegue la logica e le leggi senza scrivere. `Actor.command/4` rilegge lo stato corrente e salva la transizione. Dopo cinque secondi di inattività il processo termina. Alla scadenza EntiaDB risveglia l'attore per ripristinare l'energia, anche se il mondo è stato chiuso e poi riaperto.

## Cosa resta in memoria

| Modalità | Ciclo di vita |
| --- | --- |
| `runtime :passive` | Dati ed effetti spaziali consultabili senza PID |
| `runtime :on_demand` | Attivazione al primo comando o messaggio pronto, poi arresto dopo `idle_timeout` |
| `runtime :resident` | Avvio alla creazione e alla riapertura, ibernazione durante le pause |

Ogni attore ha un indirizzo `{tipo, id}` nel mondo. Il Registry risolve il PID sul nodo. Il processo conserva il lease e i soli dati locali scelti dal modulo. EntiaDB mantiene lo stato autorevole. Le letture di `World` non attivano gli attori.

### Caricare solo le celle visibili

```elixir
{:ok, world} = EntiaWorld.create(Demo.Park,
  id: "park",
  projection: [:x, :y, :energy],
  cache_cells: 32,
  cache_idle: 30_000
)

[] = EntiaWorld.World.cached_cells(world)
:ok = EntiaWorld.close(world)
```

- `World.observe/2` interroga l'indice nativo, scarta le celle vuote e apre una proiezione ETS compressa per ogni cella consultata. I lettori la condividono. Al raggiungimento del limite esce una delle celle usate meno di recente. Una verifica periodica libera quelle rimaste inattive per almeno `cache_idle` millisecondi.
- La proiezione predefinita contiene `x` e `y`. `projection: nil` disattiva la cache. `World.sync_projection/1` attende le celle già aperte. Le letture di visualizzazione possono seguire un commit con ritardo. `fresh: true` usa direttamente il database.
- Un modulo `visibility MyPolicy` implementa `visible?(viewer, candidate)`. In presenza di una policy l'osservazione legge i record autorevoli prima di filtrare i campi. `public: false` esclude un campo dai risultati. L'applicazione deve autenticare il richiedente prima di selezionare `as:`.
- `World.nearby/3` restituisce attori completi. Il raggio è esatto, con un massimo di 256 celle candidate e 1.000 risultati. Una vista che attraversa più celle può includere revisioni diverse.
- Per un consumatore backend che richiede una revisione precisa usa `World.snapshot(world, at: {x, y}, fields: [:x, :y])` e `World.subscribe/2` con le stesse opzioni e `since: revision`. I dati nativi sono riservati al backend. Conferma gli aggiornamenti con `EntiaDB.demand(sub)` e riparti dallo snapshot dopo `:resync_required`. La finestra predefinita è di 128 messaggi.

## Estendere un mondo

- `use EntiaWorld.Ability, requires: [:energy]` permette di condividere campi, comandi e leggi. `ability Movement, speed: 2` rende disponibile `ctx.opts[:speed]` al gestore. Le collisioni tra campi o comandi e gli handler mancanti falliscono in compilazione.
- `law MyLaw` richiama `validate(ctx, opts)` prima del commit. Restituisci `:ok` o `{:error, reason}`. `ctx.before`, `ctx.state` e `ctx.changes` descrivono stato precedente, proposta e campi modificati.
- `belongs_to :team` crea il campo `team_id` e un gruppo EntiaDB. Il tipo `:team` dichiara `has_many :agent` e legge i membri con `World.children(team, :agent)`. Ogni attore conserva il proprio lease. Le regole di rimozione dei figli spettano al gioco.
- `mission :work, MyMission` collega `start/2` e `handle_event/3`. `phase(ctx, :returning, after: 500, data: data)` salva avanzamento e scadenza. `complete(ctx)` chiude la missione. Ogni attore può avere una missione attiva.
- `emits :signal, radius: 10` e `reacts_to :signal` descrivono effetti locali. `World.effects(actor)` restituisce le sorgenti compatibili alla distanza corretta. La logica applicativa decide come reagire.
- `Actor.actions(actor, principal)` e `Actor.missions(actor, principal)` espongono le opzioni consentite da `authorize/3`. I comandi ricontrollano i permessi sullo stato corrente. `Actor.send/4`, `Actor.event/4`, snapshot e subscription sono API interne fidate.

## Consegna e recupero

Dentro un callback usa `deliver(ctx, {:agent, 2}, :note, text: "Ready")` per spedire un messaggio nella stessa transazione dello stato. Il mittente diventa `ctx.from` sul destinatario. Il commit include anche la conferma del messaggio in elaborazione. Le modifiche ordinarie usano `:patch`. I conflitti di revisione consentono due nuovi tentativi. Evita effetti esterni nei callback.

Un crash prima del commit lascia il messaggio in coda. Un rifiuto esplicito registra il lavoro nella collezione `ew_failure` e conferma la ricezione. Il callback `handle_info/2` gestisce i messaggi OTP locali, che possono andare persi. La rimozione cancella la mailbox e conserva una traccia persistente per impedire il riuso dell'identità.

`EntiaWorld.create/2` riapre lo stesso mondo con modulo, percorso e ID uguali. La persistenza predefinita è `:durable` con WAL. `persistence: {:buffered, 25}` raggruppa le scritture su disco e può perdere gli ultimi aggiornamenti in caso di arresto improvviso. Per cambiare lo schema incrementa la versione e implementa `migrate(old_version, state)`. Usa stringhe per i valori dinamici e atomi definiti nel codice per i nomi.

## Prove riproducibili

```sh
mix precommit
mix run bench/world.exs 500
EW_CACHE=off mix run bench/world.exs 500
mix run bench/world.exs 500 10000
mix run examples/mining.exs 500
```

Il [benchmark](bench/world.exs) usa 500 agenti con uno storico privato di 512 interi, 32 richieste concorrenti, raggio 5, al massimo 32 risultati e scritture bufferizzate a 25 ms. La tabella riporta la mediana dei p99 di tre esecuzioni locali alternate. Il tempo di sincronizzazione tra le fasi è escluso.

| Fase | Lettura diretta | Cache per cella |
| --- | ---: | ---: |
| Prima osservazione | 11,96 ms | 5,48 ms |
| Lettura e comando di movimento | 4,54 ms | 5,69 ms |
| Osservazione dopo i movimenti | 7,07 ms | 0,71 ms |

Con 10.000 oggetti aggiuntivi fuori vista, 10 celle e la tabella dei riferimenti occupavano 129.168 byte in ETS. La proiezione compressa dell'intero mondo con gli stessi campi occupava 1.948.232 byte. Questa misura riguarda soltanto le tabelle ETS. I risultati dipendono dalla densità, dalla macchina e dal rapporto tra letture e scritture.

L'[esempio di missione](examples/mining.exs) verifica la consegna tra attori e la conservazione delle risorse in un gruppo di partecipanti noto in anticipo. Il [documento di architettura](docs/architettura.md) conserva anche le idee per le prossime integrazioni.
