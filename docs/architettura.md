# EntiaWorld — mondi persistenti e attori OTP

Proposta di architettura, 17 dicembre 2026. Gli esempi Elixir ed EAL descrivono
il contratto desiderato. Il [README](../README.md) descrive l’API implementata e le verifiche riproducibili.
Per le funzioni già disponibili nel database fa fede la
[guida di EntiaDB](https://github.com/elchemista/entia_db/blob/master/docs/guide.md).

## Obiettivo

Uno sviluppatore deve poter aggiungere una miniera, un pirata o un agente
componendo capacità in un modulo. L'identità sopravvive al processo che la
esegue. Il costo dei processi segue il lavoro simultaneo, anche se il mondo
contiene centinaia di migliaia di oggetti.

| Livello | Responsabilità |
| --- | --- |
| EntiaDB | Identità, appartenenza al mondo, stato, gruppi e relazioni, indici spaziali, revisioni, lease, mailbox, scadenze, subscription, transazioni ed EAL |
| EntiaWorld | Definizioni, runtime OTP, attivazione, transizioni, leggi, missioni, effetti, osservazione e simulazione |
| Atlas, IsoRealm o altro gioco | Tipi concreti, contenuti, regole, permessi, coordinate, generazione, presentazione e client |

La simulazione funziona anche senza Phoenix, browser o giocatori connessi.
Elixir e OTP eseguono la logica. EntiaDB conserva lo stato autorevole. L'engine
può essere una libreria Mix senza dipendenze dal codice dei giochi.

## World

Una definizione di mondo descrive tipi ammessi, leggi, politiche di rimozione,
visibilità, tempo e spazio opzionale. Più partite condividono la definizione
compilata. Ciascuna ha un'identità persistente, una versione e opzioni proprie.
Un mondo economico può fare a meno di coordinate.

```elixir
defmodule Atlas.Universe do
  use EntiaWorld.World, version: 1

  space :cartesian, dimensions: 2, cell_size: 32
  clock :realtime
  actor Atlas.Star
  actor Atlas.Asteroid
  actor Atlas.Fleet
  actor Atlas.Empire
  actor Atlas.Market
  actor Atlas.Pirate
  law ResourceConservation
  law MovementLimits
  law CombatPolicy
  visibility SensorVisibility
end

{:ok, world} = EntiaWorld.create(Atlas.Universe, name: "Andromeda", seed: 12345)
```

Per IsoRealm si possono registrare edifici, strade, veicoli, nodi di rete,
cittadini e agenti. Una legge sul traffico regola il transito. Le coordinate
del renderer isometrico derivano dalla posizione fisica. La regione può
mantenere la sua interfaccia di osservazione mentre il database conserva le
entità dinamiche e le revisioni.

### Supporto nativo desiderato in EntiaDB

Il motore genera le dichiarazioni EAL dalla DSL. Il database deve poter
raggruppare più tipi di record mediante una chiave comune e restringere
all'istanza del mondo le letture, gli aggiornamenti e gli indici spaziali.
Esempio indicativo del primo livello, riferito ai record di stato degli attori.

```text
DEFINE WORLD universe BY world_id FOR fleet, asteroid, market
  SPATIAL USING x, y CELL 32
END
```

- Distinguere il nome della definizione dalla chiave dell'istanza. Due mondi
  con le stesse coordinate devono essere osservabili indipendentemente.
- Cercare per mondo, per tipo nel mondo e per cella nel mondo. Aggiungere
  indici più specifici solo dopo averne misurato il beneficio.
- Aggiornare stato, posizione, uscita e ingresso nei gruppi nello stesso
  commit. Un record privo di posizione appartiene comunque al mondo.
- Evitare un GenServer globale, scansioni complete e copie dello stato per
  ogni lettore. Le letture passano dal DB o da proiezioni ETS condivise.
- L'appartenenza a un mondo è distinta dalla proprietà delle scritture.
  Mantenere gli ID esistenti. Per ID locali ripetibili l'engine deve costruire
  una chiave persistente che includa l'istanza. Un filtro di lettura non
  costituisce autorizzazione.
- Le leggi di gioco restano in EntiaWorld. Vincoli che devono valere per ogni
  writer possono essere implementati come regole EAL. Le operazioni dirette
  su record e gli indirizzi delle mailbox richiedono un controllo esplicito
  del mondo e dei permessi prima di essere esposti a un client.

## Actor e Ability

Ogni tipo ha una definizione versionata condivisa. La DSL fornisce schema,
validazione, indici, relazioni, gruppi, handler, missioni, metadati visuali e
descrizione delle azioni. In EntiaDB si conservano i dati e i riferimenti
dichiarativi versionati. Il codice eseguibile è risolto da un catalogo di
moduli compilati. Evitare closure persistite e atomi creati da input esterno.

```elixir
defmodule Atlas.Fleet do
  use EntiaWorld.Actor, type: :fleet, version: 1

  field :name, :string
  field :fuel, :integer, default: 100
  belongs_to :empire
  has_many :ships
  ability Spatial
  ability Navigation
  ability Cargo, capacity: 1000
  ability Mining
  mission MiningExpedition
  law FuelConsumption
  emits SensorField, radius: 500
  reacts_to Radiation

  visual do
    model "fleets/cruiser.glb"
    animation :moving, "engine_trail"
    sound :attack, "laser"
  end

  runtime :on_demand, idle_timeout: 30_000
end
```

Una `ability` può aggiungere campi, comandi, eventi, requisiti e validazioni.
Si conserva il nome già usato da Atlas. `@behaviour` identifica il contratto
Elixir. Un pirata può combinare Navigation, Combat, Cargo e AutonomousDecision
senza modificare il runtime. Risolvere a compilazione i campi richiesti, le
collisioni tra comandi o campi e gli handler mancanti. Una sola implementazione
per comando. Reazioni multiple seguono un ordine dichiarato e verificabile.

Le istanze memorizzano identità, riferimento alla definizione e versione,
appartenenza al mondo, stato specifico e opzioni convalidate. Una variante
può cambiare parametri e asset senza duplicare il modulo. Una migrazione
esplicita trasforma lo stato vecchio senza azzerare risorse, ID o missioni.

## Ciclo di vita

```text
creazione → persistente → attivazione → esecuzione → commit
                 ↑                         │           │
                 └──── passivazione ───────┴───────────┘
                                           ├─ ibernazione → risveglio
                                           └─ rimozione definitiva
```

| Politica | Esempio | Esecuzione |
| --- | --- | --- |
| passive | Stella, albero | Letture ed effetti senza PID dedicato |
| on_demand | Asteroide, mercato, battaglia | Attivazione su lavoro, chiusura dopo inattività |
| resident | Impero | Vive anche offline e si iberna quando inattivo |

Il Registry risolve l'identità persistente sul nodo. Il DynamicSupervisor
avvia il lavoratore. Il lease EntiaDB protegge il commit. Un riavvio deve
poter riprendere da stato, revisione e mailbox, anche dopo la perdita del PID.
I messaggi di lavoro si indirizzano all'identità logica. Un PID è utile solo
per comunicazioni locali mentre è attivo.

| Callback opzionale | Contratto |
| --- | --- |
| `handle_create/2` | Propone lo stato iniziale durante la creazione |
| `handle_activate/2` | Inizializza il contesto locale a ogni avvio |
| `handle_command/3` | Riceve comando, parametri e contesto autorizzato |
| `handle_event/3` | Reagisce a un evento di dominio |
| `handle_message/3` | Consuma un messaggio persistente |
| `handle_info/2` | Gestisce messaggi OTP ordinari destinati al processo attivo |
| `handle_idle/1` | Sceglie se attendere, ibernarsi o passivarsi |
| `handle_passivate/1` | Rilascia risorse locali durante una chiusura ordinata |
| `handle_remove/2` | Propone la rimozione, inclusi vincoli e conseguenze |
| `migrate/2` | Trasforma lo stato di una versione precedente |

```elixir
defmodule Atlas.Asteroid do
  use EntiaWorld.Actor, type: :asteroid, version: 1
  field :resources, :map, default: %{}
  field :mining_speed, :float, default: 1.0
  ability Spatial
  ability Extractable
  runtime :on_demand, idle_timeout: 5_000

  @impl true
  def handle_event(:depleted, _payload, ctx) do
    ctx |> emit(:asteroid_depleted) |> remove()
  end

  @impl true
  def handle_info(:refresh_cache, ctx), do: {:ok, clear_cache(ctx)}
end
```

Il runtime consuma prima i propri messaggi interni. I messaggi OTP ordinari
possono andare persi. Un evento che deve sopravvivere al crash usa una
mailbox durabile. Anche le modifiche proposte da un callback personalizzato
seguono il percorso di validazione comune. Nessuna scrittura indispensabile
dipende dall'esecuzione di un callback di chiusura.

Passivare termina il PID e rilascia il lease. Ibernare conserva il PID.
Rimuovere modifica il mondo. La politica di rimozione deve decidere come
trattare figli, riferimenti, scadenze e messaggi tardivi. Una rimozione deve
essere idempotente. Conservare l'esaurimento degli oggetti procedurali per
impedire che la rigenerazione li ripristini.

## Un percorso per ogni transizione

1. Risolvere mondo, destinatario, identità del richiedente e permessi.
2. Leggere solo i dati necessari e le relative revisioni. Acquisire le
   autorità richieste dall'operazione.
3. Il comando, la missione o l'evento propone una transizione pura.
4. Applicare le leggi dell'attore, del mondo e dell'interazione, selezionate
   per tipo, capacità ed evento. Verificare anche lo stato risultante.
5. Salvare atomicamente stato, controlli di versione, messaggi, scadenze e
   conferma del messaggio elaborato. In caso di conflitto rivalutare i dati.
6. Dopo il commit aggiornare le proiezioni e notificare gli osservatori.
   Prevedere chiavi di idempotenza per effetti esterni e comandi ritentati.

```elixir
def travel(actor, destination, ctx) do
  route = Navigation.route(actor, destination, ctx)

  transition(actor)
  |> set(:fuel, actor.fuel - route.fuel)
  |> set(:status, :travelling)
  |> schedule(:arrival, at: route.arrival_at)
  |> emit(:fleet_departed)
end
```

Stessa funzione per simulazione, anteprima, test ed esecuzione. Passare
tempo e casualità nel contesto per rendere le decisioni riproducibili.

Una flotta può appartenere a un impero nel gioco e ottenere un'autorità di
scrittura autonoma. Ogni record mantiene un solo proprietario. Usare i gruppi
di membri per coordinare attori indipendenti. Per aggiornamenti indivisibili
tra più proprietari, acquisire le autorità in ordine stabile, rilasciarle
in caso di conflitto e riprovare con limiti. Evitare attese circolari fra PID.

## Tempo, mailbox e missioni

La produzione continua si ricava dal tempo trascorso o da campi temporali.
Si pianificano soltanto istanti che richiedono una decisione. Una missione
conserva fase, avanzamento, prossimo evento e dati di ripresa.

Per una flotta mineraria le fasi sono partenza, arrivo, estrazione, ritorno
e scarico. Più flotte sullo stesso asteroide condividono un processo durante
l'estrazione. Il calcolo usa tempo effettivo, velocità, disponibilità e
capacità delle stive. Salvare insieme quantità prelevata, carichi e fase.
Alla ripresa dopo un crash la somma delle risorse deve essere conservata.

Estensione desiderata di EntiaDB per attori senza lease attivo, qui in
pseudocodice.

```elixir
EntiaDB.on_ready(db, :fleet, fn address ->
  EntiaWorld.activate(address)
end)
```

Il database mantiene la scadenza. Alla maturazione segnala l'indirizzo con
lavoro pronto. Il runtime acquisisce il lease e riceve il messaggio. Recuperare
anche il lavoro già pronto al riavvio o dopo la perdita di un lease, con
consegna limitata e deduplicazione delle attivazioni. Una notifica è un
suggerimento di risveglio, la conferma avviene solo nel commit del lavoro.
Evitare un processo in attesa per ogni viaggio futuro.

## Osservazione, effetti e agenti

```elixir
World.get(world, actor_id)
World.nearby(world, {100, 200}, radius: 50)
World.find(world, type: :asteroid, limit: 50)
World.create_actor(world, Fleet, attrs)
World.remove_actor(world, actor_id)

World.observe(world,
  as: pirate,
  radius: 200,
  fields: [:type, :position, :status],
  limit: 50
)

Actor.actions(fleet, context)
Actor.missions(fleet, context)
Actor.command(fleet, :travel, destination: target)
Actor.send(planet, :attacked, damage: 25)
Actor.subscribe(market)
```

Il contesto autenticato limita le identità utilizzabili con `as`. Giocatori,
agenti autonomi e bot ricevono le sole osservazioni consentite, uno schema
delle azioni ammesse e gli stessi controlli sui comandi. L'interfaccia non
concede accesso arbitrario al DB o ai PID.

Sottoscrivere le celle interessate, filtrare per geometria e visibilità,
proiettare solo i campi richiesti. Lo snapshot iniziale e i delta devono
essere coerenti per revisione. Limitare gli aggiornamenti pendenti e
risincronizzare un lettore lento. Un campo di radiazione, un sensore o una
zona protetta può influenzare i vicini anche quando l'emettitore è passivo.
Gestire le aree che oltrepassano il bordo di una cella.

## Migrazione da Atlas

Punto di partenza [Atlas fa210f2](https://github.com/elchemista/atlas/tree/fa210f20368cb951af390e36b1704f55e279fbef).
Trasferire i meccanismi comuni e rimuovere i percorsi sostituiti.

| Origine | Destinazione |
| --- | --- |
| Universe.Object, Object.Validation, Core.Extensions | Actor, catalogo e validazione delle definizioni |
| Universe.Ability, Law, Effect | Capacità componibili, leggi ed effetti |
| Object.Runtime, Game.ObjectActivity, Game.Empire | Runtime condiviso, politiche di attivazione, ibernazione e passivazione |
| Storage.Mailbox, Game.EventQueue, Storage.transaction | Consegna durabile, risveglio e commit delle transizioni |
| MissionBehaviour, MissionWork | Missioni a fasi e ripresa |
| WorldView, WorldFeed, MapInterest | Proiezioni condivise e osservazione limitata |
| Simulatore e telemetria | Misure riproducibili del carico |

Per Atlas mantenere il percorso client JS → LiveView → Empire → altri
attori ed EntiaDB. Empire resta il processo del giocatore anche offline.
LiveView inoltra le azioni senza conservare la mappa. Rispettare il protocollo
delle celle limitate, le versioni dei settori e le coordinate statiche dei
corpi. La rotazione visiva rimane nel client. Una cintura mantiene seme,
versione del generatore e prelievi per indice senza materializzare ogni roccia.

Usare proiezioni ETS compresse condivise, messaggi piccoli e gruppi di lavoro
limitati. Tenere solo riferimenti e dati caldi nei processi. Misurare l'effetto
del GC manuale prima di abilitarlo come politica. La soglia di Atlas non è
un valore universale.

## Sequenza e criteri di verifica

1. EntiaDB con mondi indicizzati, appartenenza e celle isolate. Verificare
   rollback, riapertura, spostamenti, rimozioni e subscription.
2. Risveglio di mailbox pronte, anche se il destinatario era passivo al crash.
3. EntiaWorld con Actor, Ability, Runtime, Transition e Law. Aggiungere
   missioni, osservazione, effetti e metadati una volta funzionante il ciclo.
4. Prima integrazione in Atlas con una missione mineraria completa e più
   flotte concorrenti. Conservare identità, risorse, tempi e revisioni.
5. Provare IsoRealm con una seconda famiglia di attori e leggi indipendenti.
6. Per Atlas iniziare dalla partita reale con 500 giocatori, poi regressioni,
   controlli statici e benchmark mirati. Misurare BEAM, ETS, RSS, generatore
   di carico, code, latenza p50/p99, ritardo scadenze e recupero dopo crash.

Nel [rapporto di Atlas](https://github.com/elchemista/atlas/blob/fa210f20368cb951af390e36b1704f55e279fbef/docs/development/entia-spatial-load.md)
il picco BEAM campionato è sceso da 5.592 a 2.345 MiB con cambiamenti
combinati anche ai bot. Il ritardo p99 degli eventi era ancora 50,25 s.
La simulazione comprendeva i bot nella VM ed escludeva Chromium e LiveView.
Questi dati sono un riferimento da confrontare a parità di carico.
