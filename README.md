# Testbed SD-WAN vs Legacy IPsec

Documento di riferimento tecnico che descrive l'architettura, la configurazione e la metodologia sperimentale del testbed.

---

## 0. Fase 0 — Struttura base del repository
**Perché si fa:** per gestire l'intero laboratorio con un doppio clic e mantenere pulita la repository pubblica su GitHub (evitando file temporanei o di sistema).

- `script command/avvia.command`: avvia Docker Desktop (se chiuso), builda e avvia i container con `docker compose up -d --build`.
- `script command/clean.command`: spegne e rimuove i container e le reti con `docker compose down --remove-orphans`.
- `script command/push.command`: esegue `git add`, `commit` e `push` automatico verso `https://github.com/Tiume001/testbed.git`.
- `.gitignore`: esclude file di sistema macOS (`.DS_Store`), cache Python, ambienti virtuali, `.env` e log temporanei.

---

## 1. Fase 1 — Architettura Docker (5 Nodi, 4 Reti) e `docker-compose.yml`
Per mantenere il progetto essenziale (senza dashboard web/orchestratore), l'infrastruttura è composta da **5 container (i 5 nodi di rete)** collegati da **4 reti Docker** isolate con subnet statiche.

### I 5 Nodi (Container)
| Nodo | Ruolo | Reti collegate |
|---|---|---|
| `branch-client` | Endpoint filiale che genera traffico/ping verso HQ | `branch_lan` |
| `branch-gateway` | Router/Gateway filiale (gestisce tunnel IPsec / SD-WAN) | `branch_lan`, `wan1_net`, `wan2_net` |
| `wan-router` | Router ISP centrale su cui si applica `tc netem` | `wan1_net`, `wan2_net` |
| `hq-gateway` | Router/Gateway sede centrale (termina tunnel IPsec / SD-WAN) | `wan1_net`, `wan2_net`, `hq_lan` |
| `hq-server` | Endpoint applicativo HQ (destinazione dei ping) | `hq_lan` |

### Le 4 Reti Docker
| Rete | Subnet suggerita | Scopo |
|---|---|---|
| `branch_lan` | `10.20.1.0/24` | LAN interna della filiale (`branch-client` ↔ `branch-gateway`) |
| `wan1_net` | `198.51.100.0/24` | Link WAN 1 primario (veloce: ~10 ms RTT, 100 Mbit/s) |
| `wan2_net` | `203.0.113.0/24` | Link WAN 2 secondario (più lento: ~70 ms RTT, 25 Mbit/s) |
| `hq_lan` | `10.10.1.0/24` | LAN interna HQ (`hq-gateway` ↔ `hq-server`) |

### Schema del percorso end-to-end
```text
branch-client (10.20.1.10)
      │  [branch_lan]
branch-gateway (10.20.1.1 | 198.51.100.20 | 203.0.113.20)
      │  [wan1_net]           │  [wan2_net]
  wan-router (198.51.100.1 | 203.0.113.1)  <-- qui agisce tc netem
      │  [wan1_net]           │  [wan2_net]
hq-gateway (10.10.1.1 | 198.51.100.10 | 203.0.113.10)
      │  [hq_lan]
hq-server (10.10.1.10)
```

### File `docker-compose.yml`
**Perché si fa:** `docker-compose.yml` serve a definire e collegare tutti i 5 nodi e le 4 reti virtuali in un unico file, così Docker crea l'intera topologia di rete con IP fissi e un solo comando.

È stato definito il file [`docker-compose.yml`](docker-compose.yml) con i 5 servizi e le 4 reti Docker:
- **Routing sui nodi intermedi**: `wan-router`, `hq-gateway` e `branch-gateway` usano `net.ipv4.ip_forward: 1` (per instradare pacchetti tra le reti) e `privileged: true` (per `tc netem`, tunnel SD-WAN e IPsec).
- **Routing sugli endpoint**: `branch-client` e `hq-server` usano `cap_add: [NET_ADMIN]` per sostituire il gateway di default Docker (`.254`) con il rispettivo gateway LAN (`.1`).
- **Gateway Docker `.254`**: ogni rete riserva `.254` al bridge Docker dell'host, lasciando `.1`, `.10`, `.20` liberi per i container.
- **Volumi `:ro`**: `entrypoint.sh`, `sdwan_agent*.sh` e `ipsec.conf` sono montati in sola lettura per poterli modificare senza ricostruire le immagini ogni volta.

---

## 2. Fase 2 — `Dockerfile`, `entrypoint.sh`, IPsec e Agenti SD-WAN
**Perché si fa:** il `Dockerfile` serve a costruire il sistema operativo di ogni singolo nodo (partendo da `debian:bookworm-slim`, con `DEBIAN_FRONTEND=noninteractive` per non chiedere conferme), scaricare solo i pacchetti di rete necessari, copiare le configurazioni e lanciare automaticamente `/entrypoint.sh` all'avvio per configurare le rotte e aprire le connessioni.

### Nodi base (`branch/client`, `hq/server`, `wan`)
Scaricano solo i 4 pacchetti essenziali:
- **`iproute2`**: fornisce i comandi `ip` (interfacce, rotte e tunnel) e `tc` (Traffic Control / `netem`, usato su `wan-router` per emulare ritardo, packet loss e banda).
- **`iptables`**: permette di gestire le regole firewall e abilitare il transito (`FORWARD`) dei pacchetti.
- **`iputils-ping`**: fornisce `ping`, strumento principale per misurare RTT e pacchetti persi.
- **`procps`**: fornisce `ps`, `pgrep` e `pkill` per monitorare o fermare i processi dentro i container.

### Gateway (`branch/gateway`, `hq/gateway`)
Oltre ai 4 pacchetti base, installano:
- **`strongswan`**, **`strongswan-pki`**, **`libstrongswan-standard-plugins`**, **`libstrongswan-extra-plugins`**, **`libcharon-extra-plugins`**: il software VPN IPsec (IKEv2) e i relativi plugin crittografici per i tunnel tra filiale e sede centrale.
- **`kmod`**: utility per i moduli kernel usata da strongSwan.
- Copiano inoltre `ipsec.conf` e `ipsec.secrets` (con permessi `chmod 600` su `ipsec.secrets`).

### Script `entrypoint.sh` (Perché servono e come si collegano ai `Dockerfile`)
- **Collegamento con `Dockerfile` e `docker-compose.yml`:**
  1. Ogni `Dockerfile` copia lo script (`COPY entrypoint.sh /entrypoint.sh`), lo rende eseguibile e imposta `ENTRYPOINT ["/entrypoint.sh"]`, così Docker lo avvia automaticamente appena parte il container.
  2. In `docker-compose.yml` lo stesso file viene anche montato come volume `:ro` (`./.../entrypoint.sh:/entrypoint.sh:ro`): in questo modo se modifichi uno script non devi ricostruire l'immagine (basta che il file sul Mac abbia i permessi `chmod +x`).
- **Cosa fa ogni gruppo di `entrypoint.sh`:**
  - **Client e Server (`branch/client`, `hq/server`):** non creano i cavi virtuali (ci pensa già Docker), ma cancellano il gateway di default `.254` messo da Docker e impostano come gateway il proprio router LAN (`10.20.1.1` o `10.10.1.1`). Così qualsiasi pacchetto in uscita passa obbligatoriamente dal gateway.
  - **Gateway (`branch/gateway`, `hq/gateway`):** fanno da porta tra LAN e WAN: impostano **WAN 1** come linea primaria (`metric 10`) e **WAN 2** come secondaria (`metric 20`), forzano con le rotte `/32` il passaggio da `wan-router`, adattano l'MSS TCP per i tunnel e avviano **strongSwan** (`ipsec start`).
  - **WAN Router (`wan`):** è il nodo intermediario centrale (ISP) attraversato da tutto il traffico WAN; abilita l'inoltro tra `wan1_net` e `wan2_net` e applica con `tc netem` i valori di partenza (WAN 1: `5ms`, `100mbit`; WAN 2: `35ms`, `25mbit`).
- **Spiegazione sintetica dei comandi principali:**
  - **`ip_forward=1` e `iptables -P FORWARD ACCEPT`:** trasformano il container in un **router**, permettendogli di inoltrare pacchetti tra le interfacce.
  - **Multi-homing (`rp_filter=2`):** avendo 2 reti WAN collegate, evita che Linux scarti i pacchetti se entrano da una WAN mentre la rotta preferita punta all'altra.
  - **Bloccare ICMP redirect (`send_redirects=0` / `accept_redirects=0`):** impedisce ai gateway di parlarsi direttamente saltando `wan-router`, così tutto il traffico passa sempre da `tc netem`.
  - **Rotte `/32` via `.1`:** forzano esplicitamente ogni pacchetto tra `branch-gateway` e `hq-gateway` a passare attraverso `wan-router` (`.1`).
  - **`TCPMSS --clamp-mss-to-pmtu`:** riduce la dimensione dei pacchetti TCP per far spazio alle intestazioni dei tunnel IPsec/GRE senza frammentazione.
  - **`trap ...` + `tail -f /dev/null & wait $!`:** tiene acceso il container senza consumare CPU e lo chiude in modo pulito con `clean.command`.

### Configurazione IPsec (`ipsec.conf` e `ipsec.secrets`)
- **Perché servono:** configurano strongSwan sui due gateway per autenticare i tunnel e gestire entrambe le architetture messe a confronto:
  - **`ipsec.secrets`:** contiene la chiave condivisa (**PSK**) usata da filiale e sede centrale per riconoscersi (permessi `600` obbligatori per sicurezza).
  - **`ipsec.conf` — Scenario A (`type=tunnel`):** definisce il tunnel primario su WAN 1 (`auto=start` sulla filiale, `auto=add` su HQ) e il backup passivo su WAN 2 (`auto=add`), che interviene solo con *Dead Peer Detection* (`dpd`) quando WAN 1 cade.
  - **`ipsec.conf` — Scenario B (`type=transport`):** definisce due connessioni IPsec in modalità trasporto (`sdwan-wan1`, `sdwan-wan2`) per cifrare i pacchetti GRE (protocollo `47`) sopra entrambi i link WAN contemporaneamente.
- **Perché in Scenario A si usa `tunnel` e in Scenario B `transport` (utile per il Capitolo 3):**
  - **IPsec classico (`type=tunnel`):** il tunnel IPsec gestisce direttamente il traffico tra le due LAN su una sola linea attiva alla volta (Active/Passive). Per cambiare WAN bisogna abbattere il tunnel sulla linea guasta e rinegoziarne uno nuovo sulla seconda linea, quindi lo switch avviene solo quando il collegamento cade del tutto (non se aumenta solo il ritardo o il packet loss).
  - **SD-WAN Overlay (`GRE` + `type=transport`):** si separano il routing e la cifratura. Prima si creano due interfacce virtuali GRE sempre attive in parallelo (`sdwan-tun1` su WAN 1 e `sdwan-tun2` su WAN 2, Active/Active); poi IPsec in modalità `transport` cifra solo il traffico GRE tra i gateway. In questo modo l'agente SD-WAN può misurare di continuo la qualità di entrambe le linee e spostare il traffico su WAN 2 con un semplice cambio di rotta (`ip route replace`) non appena WAN 1 viola la soglia SLA, senza dover rinegoziare IPsec.

### Agenti SD-WAN (`sdwan_agent.sh` e `sdwan_agent_hq.sh`)
- **Perché servono:** in modalità SD-WAN (Scenario B), i due tunnel GRE (`sdwan-tun1` e `sdwan-tun2`) sono sempre accesi in parallelo. Gli agenti controllano di continuo quale linea sta rispettando la qualità richiesta (SLA) e spostano il traffico di conseguenza:
  - **Sonde parallele (ogni `0.3 s`):** inviano un `ping` con timeout breve (`0.45 s`) contemporaneamente su entrambi i tunnel per misurare subito ritardo (`RTT`) e pacchetti persi.
  - **Finestra mobile + soglia SLA (`40 ms`, `1%` loss):** se WAN 1 supera `40 ms` o perde pacchetti, l'agente sposta istantaneamente la rotta su `sdwan-tun2` con `ip route replace`.
  - **Isteresi (`3` sonde sane consecutive):** quando WAN 1 torna normale, l'agente aspetta 3 controlli positivi di fila prima di riportare il traffico su WAN 1, evitando continui avanti-indietro (*flapping*).
  - **Simmetria (`sdwan_agent_hq.sh`):** fa lo stesso controllo sul gateway HQ così sia l'andata sia il ritorno usano la stessa WAN (evitando percorsi asimmetrici).

> Tutti i file referenziati da `docker-compose.yml` sono ora presenti: il testbed è pronto per essere avviato e verificato con `script command/avvia.command`.

---

## 3. Fase 3 — Emulazione WAN (`scripts/netem_wan.sh`)
**Perché si fa:** le reti Docker sono di per sé velocissime e senza perdite. Lo script [`scripts/netem_wan.sh`](scripts/netem_wan.sh) usa `tc netem` dentro `wan-router` per trasformare `wan1_net` e `wan2_net` in due collegamenti WAN realistici e per provocare in automatico i guasti durante i test.

- **`status`**: mostra le regole `tc` attive sulle interfacce WAN 1 e WAN 2.
- **`reset`**: ripristina la baseline (`WAN 1`: `5 ms`, `100 Mbit/s`; `WAN 2`: `35 ms`, `25 Mbit/s`).
- **`delay-wan1 60ms`**: aggiunge solo ritardo su WAN 1 (**Test 1 — Solo Delay**).
- **`loss-wan1 20%`**: aggiunge solo perdita pacchetti su WAN 1 (**Test 2 — Solo Loss**).
- **`degrade-wan1 60ms 20%`**: applica insieme ritardo e perdita (**Test 3 — Delay + Loss**).
- **`down-wan1` / `up-wan1`**: simula la caduta totale della linea WAN 1 (`100%` loss) e il successivo ripristino.

---

## 4. Fase 4 — Overlay SD-WAN (`scripts/setup_sdwan_overlay.sh`)
**Perché si fa SOLO nello Scenario B (Separazione Control Plane / Data Plane):**
- Nello **Scenario A (IPsec Legacy)** *non* esiste separazione tra piano dati e piano di controllo: il tunnel IPsec (`type=tunnel`) decide staticamente quale linea usare e non c'è nessun software di controllo che misuri ritardo o loss per cambiare strada in autonomia.
- Nello **Scenario B (SD-WAN)** invece separiamo i due livelli:
  - **Data Plane (i "binari" su cui viaggiano i dati):** lo script [`scripts/setup_sdwan_overlay.sh`](scripts/setup_sdwan_overlay.sh) crea due interfacce virtuali GRE cifrate con IPsec Transport Mode sempre accese in parallelo (`sdwan-tun1` su WAN 1 e `sdwan-tun2` su WAN 2).
  - **Control Plane (il "cervello" che sceglie la strada):** gli agenti `sdwan_agent.sh` e `sdwan_agent_hq.sh` controllano la qualità delle due linee e decidono su quale dei due tunnel del Data Plane instradare i pacchetti (`ip route replace`), senza mai dover abbattere o rinegoziare IPsec.
- In breve: `setup_sdwan_overlay.sh` prepara le due strade sicure del **Data Plane**; senza questo script il **Control Plane** non avrebbe due interfacce indipendenti su cui spostare il traffico in tempo reale.

---

## 5. Fase 5 — Benchmark e Raccolta Dati (`scripts/run_benchmark.sh`)
**Perché si fa:** serve a eseguire in modo automatico e ripetibile gli stessi 3 test su entrambi gli scenari, registrando **ogni singolo ping** (senza fare medie) e l'esatto percorso usato istante per istante.

- **`setup_scenario_a` / `setup_scenario_b`**: prima di ogni cattura pulisce la configurazione precedente, attiva solo lo scenario richiesto (IPsec tunnel per A; overlay GRE + agenti SLA per B) e verifica la raggiungibilità end-to-end.
- **`start_path_logger`**: campiona ogni `0.15 s` su `branch-gateway` quale link sta instradando i pacchetti (`WAN1`, `WAN2` o `NONE`).
- **`run_single_capture`**: lancia `120` ping (`1` ogni `0.2 s` per `24 s`) mentre applica le 4 finestre (`0–4 s` Baseline, `4–10 s` Brownout con `netem_wan.sh`, `10–16 s` Caduta WAN 1, `16–24 s` Ripristino).
- **`parse_test_pair` e `build_summary_csv`**: allineano i log dei ping con la traccia del percorso e producono i dataset puliti `results/ping_delay.csv`, `results/ping_loss.csv`, `results/ping_both.csv` e il riepilogo `results/summary_comparison.csv`.

---

## 6. Fase 6 — Generazione dei Grafici (`scripts/plot_results.py`)
**Perché si fa:** trasforma i 3 dataset CSV (`ping_delay.csv`, `ping_loss.csv`, `ping_both.csv`) nei 3 grafici comparativi (`PNG` + `PDF`) in `results/plots/`, mostrando in modo immediato tutti gli elementi utili per la tesi:
- **Sorgente e destinazione**: indicato chiaramente (`branch-client 10.20.1.10 → hq-server 10.10.1.10`).
- **Le 4 fasi temporali**: fasce colorate per `Baseline` (`0–4 s`), `Brownout` (`4–10 s`), `Caduta Linea` (`10–16 s`) e `Ripristino` (`16–24 s`).
- **Ogni singolo ping `i`-esimo**: pallino al valore esatto di RTT (nessuna media) oppure `X` rossa in alto se perso.
- **WAN utilizzata istante per istante**: punti blu (`WAN 1` veloce), punti arancio (`WAN 2` lenta) e barra continua inferiore `WAN 1 / WAN 2 / DOWN`.
- **Conteggio pacchetti**: box in alto a destra con `Inviati`, `Ricevuti` e `Persi (%)`.

---

## 7. Parametri Tecnici e Specifiche di Controllo (Riferimento rapido)
Tabella riassuntiva di tutti i valori numerici configurati nel testbed, utile per l'esposizione e il Capitolo 3 della tesi:

### A) Linee WAN Baseline (`wan/entrypoint.sh`)
| Linea | Rete | Delay per direzione | RTT atteso | Banda (`rate`) | Coda (`limit`) | Packet loss |
|---|---|---|---|---|---|---|
| **WAN 1** (primaria) | `wan1_net` (`198.51.100.0/24`) | `5 ms` (andata + ritorno = ~10 ms) | ~`10 ms` | `100 Mbit/s` | `100` pacchetti (evita code lunghe/bufferbloat) | `0%` |
| **WAN 2** (backup) | `wan2_net` (`203.0.113.0/24`) | `35 ms` (andata + ritorno = ~70 ms) | ~`70 ms` | `25 Mbit/s` | default | `0%` |

### B) Scenario A — Legacy IPsec (`ipsec.conf`)
| Parametro | Valore | Descrizione e scopo |
|---|---|---|
| Modalità | `type=tunnel`, Active/Passive | Un solo tunnel attivo alla volta (`WAN 1` primario, `WAN 2` spento in standby) |
| Scambio chiavi | `IKEv2` + `PSK` (`ipsec.secrets`) | Negozia il tunnel cifrato usando la chiave condivisa tra filiale e HQ |
| Cifratura | `AES-256/128` + `SHA-256` (`modp2048`) | Protezione standard IPsec per i pacchetti tra le due LAN |
| **DPD (`dpddelay` / `dpdtimeout`)** | `5 s` / `25 s` | *Dead Peer Detection*: ogni `5 s` controlla se l'altro gateway risponde; dopo `25 s` senza risposta dichiara morta la linea. **Non rileva** ritardi o loss parziali |
| **MOBIKE (`mobike=no`)** | Disabilitato | Evita che strongSwan cambi IP in automatico; il failover resta esplicito e controllabile nel test |

### C) Scenario B — Agente SD-WAN (`sdwan_agent.sh` e `sdwan_agent_hq.sh`)
| Parametro | Valore | Descrizione e scopo |
|---|---|---|
| **Intervallo sonde (`PROBE_INTERVAL`)** | **`0.3 s`** (300 ms) | Ogni `0.3 s` manda un piccolo ping di controllo in parallelo su entrambe le WAN per accorgersi subito se la linea peggiora |
| **Timeout singola sonda (`-W`)** | **`0.45 s`** (450 ms) | Se una sonda non torna entro `0.45 s` viene considerata persa: serve per reagire in meno di 1 secondo invece di aspettare secondi interi |
| **Soglia massima RTT (`SLA_MAX_RTT`)** | **`40.0 ms`** | Limite massimo di ritardo accettabile su WAN 1 (che di base fa ~10 ms). Se nel brownout sale a `+60 ms` (~120–130 ms RTT), supera `40 ms` e scatta subito lo switch su WAN 2 (che sta a ~70 ms) |
| **Soglia massima Loss (`SLA_MAX_LOSS`)** | **`1.0%`** (e `0` drop consecutivi) | Tolleranza quasi zero alle perdite su WAN 1: appena si perde anche 1 pacchetto (o nel test `20%` loss), l'agente sposta subito il traffico su WAN 2 |
| **Finestra mobile (`LOSS_WINDOW`)** | **`10` sonde** | Calcola la % di pacchetti persi guardando solo le **ultime 10 sonde** (~3 secondi): così rileva sia una perdita improvvisa sia quando la linea è tornata pulita |
| **Isteresi ripristino (`HYSTERESIS_TARGET`)** | **`3` sonde sane consecutive** | Quando WAN 1 torna OK, aspetta **3 sonde buone di fila** (~1 secondo) prima di rientrare da WAN 2: evita continui rimbalzi (*flapping*) se la linea è instabile |
| **Soglia tolleranza WAN 2 (`SLA2_OK`)** | `loss <= 5.0%`, `< 2` drop consecutivi | Verifica solo che WAN 2 sia raggiungibile e non perda troppi pacchetti (non le mette il limite di `40 ms` perché di base WAN 2 viaggia già a ~70 ms) |
| **Tunnel Overlay** | `GRE` + IPsec `type=transport` (`proto 47`) | Tiene sempre attive due interfacce virtuali cifrate (`10.100.1.0/30` e `10.100.2.0/30`), così basta cambiare una rotta per spostare il traffico |

### D) Specifiche dei Test Benchmark (Fase 5)
| Parametro | Valore | Descrizione e scopo |
|---|---|---|
| **Ping per scenario** | **`120` ping** (`1` ogni `0.2 s`, timeout `1 s`) | Misura la qualità istante per istante per **`24 s`** senza fare medie, così nei grafici si vede ogni singolo ritardo o buco |
| **Campionamento percorso** | Ogni **`0.15 s`** su `branch-gateway` | Controlla nel kernel quale linea sta effettivamente usando il traffico (`WAN1`, `WAN2` o `NONE`) per colorare i punti e la barra sotto il grafico |
| **Finestra 1 (`0 – 4 s`)** | Baseline | Verifica il comportamento normale su WAN 1 (~10 ms, 0% loss) |
| **Finestra 2 (`4 – 10 s`)** | Brownout WAN 1 | Simula una linea degradata ma ancora viva (`+60 ms` delay, `20%` loss, o entrambi): mostra che IPsec resta bloccato su WAN 1 mentre SD-WAN scarta su WAN 2 |
| **Finestra 3 (`10 – 16 s`)** | Caduta linea WAN 1 | Simula il guasto totale (`100%` loss): mostra i ping persi da IPsec durante il failover vs zero perdite di SD-WAN (già su WAN 2) |
| **Finestra 4 (`16 – 24 s`)** | Ripristino | WAN 1 torna normale: mostra il rientro controllato (con isteresi in SD-WAN) verso la linea veloce |

---

## 8. Riassunto e Roadmap (A cosa serve ogni passaggio)
Questa scaletta riassume tutti gli step del progetto in ordine logico, così da poter spiegare chiaramente cosa fa ogni pezzo e perché è necessario:

- [x] **Fase 0 — Script di automazione e `.gitignore`**
  - *Cosa facciamo:* `avvia.command`, `clean.command`, `push.command` (in `script command/`) e `.gitignore`.
  - *A cosa serve:* avviare/spegnere l'intero laboratorio con un doppio clic, tenere pulito il repository pubblico su GitHub ed evitare di caricare file inutili (es. `.DS_Store`).
- [x] **Fase 1 — Topologia di rete (`docker-compose.yml`)**
  - *Cosa facciamo:* definiamo i 5 nodi (`branch-client`, `branch-gateway`, `wan-router`, `hq-gateway`, `hq-server`) e le 4 reti (`branch_lan`, `wan1_net`, `wan2_net`, `hq_lan`) con IP statici.
  - *A cosa serve:* crea l'infrastruttura virtuale completa (una filiale, una sede centrale e due collegamenti WAN separati che passano dal router ISP centrale).
- [x] **Fase 2 — Immagini dei nodi (`Dockerfile`) e avvio rete (`entrypoint.sh`)**
  - *Cosa facciamo:* installiamo in ogni container solo i programmi di rete necessari (`iproute2`, `iptables`, `iputils-ping`, `procps`, più `strongswan` sui gateway) e scriviamo gli script di avvio.
  - *A cosa serve:* prepara "il sistema operativo" dei nodi e imposta le rotte di base in modo che client e server possano comunicare passando davvero attraverso `wan-router` (underlay funzionante).
- [x] **Fase 3 — Emulazione dei difetti WAN (`tc netem` su `wan-router`)**
  - *Cosa facciamo:* uno script che applica a `wan-router` ritardo (`delay`), perdita pacchetti (`loss`), limite di banda o caduta totale (`down`) su WAN 1 e WAN 2.
  - *A cosa serve:* trasforma le due reti Docker perfette in due collegamenti WAN realistici (WAN 1 veloce tipo fibra ~10 ms, WAN 2 lenta tipo FTTC/4G ~70 ms) e permette di simulare guasti e degradazioni (brownout).
- [x] **Fase 4 — Configurazione Scenario A (IPsec) e Scenario B (SD-WAN)**
  - *Cosa facciamo:* configuriamo `ipsec.conf` / `ipsec.secrets` per il confronto legacy Active/Passive (Scenario A) e i due tunnel overlay + agente SLA (soglia 40 ms) per lo Scenario B.
  - *A cosa serve:* mette a confronto il comportamento tradizionale (che cambia linea solo quando il link cade del tutto) con l'approccio SD-WAN (che sposta il traffico su WAN 2 appena la qualità scende sotto la soglia SLA).
- [x] **Fase 5 — Esecuzione Benchmark e raccolta dati**
  - *Cosa facciamo:* lanciamo una sequenza automatica di 120 ping (1 ogni `0.2 s` per `24 s`) attraversando 4 fasi (`0–4 s` Baseline, `4–10 s` Brownout, `10–16 s` Caduta WAN 1, `16–24 s` Ripristino) salvando RTT, pacchetti persi e percorso usato (`WAN1`/`WAN2`/`NONE`) in CSV.
  - *A cosa serve:* produce misure oggettive e riproducibili istante per istante, senza medie che nasconderebbero i buchi di connettività.
- [x] **Fase 6 — Generazione dei grafici (`matplotlib`)**
  - *Cosa facciamo:* uno script Python legge i 3 CSV (`delay`, `loss`, `both`) e genera i 3 grafici comparativi Scenario A vs Scenario B.
  - *A cosa serve:* visualizza in modo immediato la differenza tra IPsec legacy e SD-WAN su ritardo, pacchetti persi e tempi di reazione.

---

## 9. Regole Esplicite di Cambio Collegamento e Riscontro nei Grafici
Questa sezione formalizza le regole esatte con cui avviene il passaggio tra `WAN 1` e `WAN 2` nei due scenari, così da poterle ritrovare direttamente nei tre grafici (`results/plots/`):

### Scenario A — Legacy IPsec (`ipsec.conf` + `run_benchmark.sh`)
- **Regola unica di switch (`WAN 1 → WAN 2`)**: avviene **solo alla caduta totale del collegamento (`100%` loss)**.
  - Nessuna regola su RTT o packet loss parziale: durante la fase di `Brownout` (`4–10 s`), il tunnel IPsec rimane su `WAN 1` anche con RTT oltre `120 ms` (Test 1 e 3) o con `20%` di loss (Test 2 e 3).
  - Nella fase `Caduta Linea WAN 1` (`10–16 s`), il failover su `WAN 2` avviene dopo il rilevamento del link down (`3 s` nel benchmark, cioè intorno a `t ≈ 13.4–13.6 s`, con `17` ping persi), e il rientro su `WAN 1` avviene dopo il ripristino (`t ≈ 16.8–17.8 s`).
  - La linea a `40 ms` visibile nel pannello A è solo un **riferimento visivo** per il confronto con lo Scenario B e non è monitorata da IPsec.

### Scenario B — SD-WAN Overlay (`sdwan_agent.sh` e `sdwan_agent_hq.sh`)
Entrambi i gateway inviano sonde parallele ogni **`0.3 s`** (`timeout = 0.45 s`) su `sdwan-tun1` (WAN 1) e `sdwan-tun2` (WAN 2), mantenendo una finestra mobile sulle ultime **`10` sonde** (~`3 s`):

| Transizione | Condizione esatta nel codice (`SLA1_OK`, `SLA2_OK`) | Effetto visibile nei grafici |
|---|---|---|
| **Switch `WAN 1 → WAN 2`** | `CURRENT_PATH = WAN1` e `SLA1_OK == 0`, cioè **almeno una** tra:<br>1) `RTT1 >= 40.0 ms` (`SLA_MAX_RTT`)<br>2) `LOSS1 > 1.0%` (`SLA_MAX_LOSS`, quindi **≥ 1 sonda persa su 10**)<br>3) `CONSEC_LOSS1 > 0` o timeout (`RTT1 >= 900 ms`)<br>*con `WAN 2` sana (`RTT2 < 900 ms`, `LOSS2 <= 5.0%`, `< 2` loss consecutive) o migliore di `WAN 1`.* | - **Test 1 (Solo Delay)**: al primo ping con `121.0 ms` (`t = 4.2 s`), scatta la regola `RTT ≥ 40 ms` → a `t = 4.4 s` il traffico è già su WAN 2 (`0` persi).<br>- **Test 2 (Solo Loss)**: RTT resta `< 40 ms`, ma le sonde perse nei primi secondi di brownout attivano `Loss > 1%` → switch su WAN 2 a `t = 6.2 s` (`3` ping persi; i 2–3 punti a `~42 ms` sono il breve transitorio asimmetrico tra Branch e HQ).<br>- **Test 3 (Delay + Loss)**: scattano entrambe le regole → switch immediato a `t = 4.4 s` (`1` ping perso). |
| **Rientro `WAN 2 → WAN 1`** | `CURRENT_PATH = WAN2` e `SLA1_OK == 1` (`RTT1 < 40.0 ms` **E** `LOSS1 <= 1.0%` **E** `CONSEC_LOSS1 == 0`) per **`HYSTERESIS_TARGET = 3` sonde consecutive**. | Dopo il ripristino (`t = 16.0 s`), la finestra da `10` sonde di WAN 1 contiene ancora le perdite della fase `Link_Down` (`10–16 s`). Servono quindi `10` sonde sane per azzerare `LOSS1` (`0/10 = 0.0% <= 1.0%`) più ulteriori `2` sonde per completare le `3` verifiche consecutive: ecco perché in tutti e 3 i grafici lo Scenario B rientra su WAN 1 intorno a **`t ≈ 21.0–21.6 s`** (~`5 s` dopo `t = 16.0 s`). |
| **Fallback `WAN 2 → WAN 1`** | Se su `WAN 2` con `SLA1_OK == 0`, rientra su `WAN 1` solo se `WAN 2` cade (`SLA2_OK == 0` e `CONSEC_LOSS2 >= 2`) e `WAN 1` risponde (`CONSEC_LOSS1 == 0`). | Non attivato nei 3 test perché `WAN 2` resta sempre attiva. |

---

## 10. Conclusioni
Dai risultati raccolti nei tre esperimenti (`results/summary_comparison.csv` e grafici in `results/plots/`) emerge chiaramente che l'approccio **SD-WAN Overlay (Scenario B)** è superiore al **Legacy IPsec Active/Passive (Scenario A)** sotto tutti gli aspetti legati alla continuità del servizio e al rispetto dei requisiti applicativi (SLA):

- **Abbattimento dei pacchetti persi e protezione dai *brownout***:
  - **Test 1 (Solo Delay +60 ms)**: `0` ping persi (`0.0%`) con SD-WAN contro `17` persi (`14.2%`) con IPsec; inoltre SD-WAN evita la permanenza a `122–131 ms` instradando subito su `WAN 2` (`~75 ms`).
  - **Test 2 (Solo Loss 20%)**: `3` ping persi (`2.5%`) con SD-WAN contro `32` persi (`26.7%`) con IPsec.
  - **Test 3 (Delay + Loss)**: `1` ping perso (`0.8%`) con SD-WAN contro `27` persi (`22.5%`) con IPsec.
- **Zero interruzioni sul guasto totale (`Link Down`)**: grazie al passaggio preventivo su `WAN 2` durante il *brownout* e ai tunnel Active/Active già negoziati, SD-WAN assorbe la caduta completa di `WAN 1` senza perdere alcun pacchetto nella fase `10–16 s`.
- **Il compromesso sul rientro (`WAN 2 → WAN 1`)**:
  - Osservando la fase di *Ripristino* (`16–24 s`), lo **Scenario B** rimane più a lungo sulla linea secondaria `WAN 2` (~`5 s` dopo il ripristino, rientrando intorno a `t = 21.0–21.6 s`), mentre lo **Scenario A** torna più rapidamente su `WAN 1` (`t ≈ 16.8–17.8 s`).
  - Questo rientro più veloce di IPsec comporta però dei **rischi operativi**: se la linea primaria torna su in modo intermittente (*flapping*), un rientro immediato provoca continui switch e abbattimenti/rinegoziazioni del tunnel (con ulteriori perdite di pacchetti durante la transizione, come osservabile nei Test 2 e 3 in Scenario A).
  - La maggiore permanenza su `WAN 2` in **SD-WAN** è invece una scelta conservativa voluta (svuotamento della finestra da `10` sonde + `3` verifiche consecutive sane): poiché su `WAN 2` il traffico sta già procedendo senza perdite (`0%` loss), il sistema privilegia la **stabilità della connessione** rispetto alla velocità di rientro, attendendo la certezza statistica che `WAN 1` sia davvero stabile — comportamento del tutto coerente con i timer di *hold-down* / *dampening* dei controller SD-WAN reali.
