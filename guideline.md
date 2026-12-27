# Guideline — Costruzione del Testbed SD-WAN vs Legacy IPsec

Documento di riferimento passo-passo per progettare, implementare e spiegare l'architettura del testbed. Verrà aggiornato man mano che viene completato ogni componente.

---

## 0. Struttura base del repository (Completata)
- `avvia.command`: avvia Docker Desktop (se chiuso), builda e avvia i container con `docker compose up -d --build`.
- `clean.command`: spegne e rimuove i container e le reti con `docker compose down --remove-orphans`.
- `push.command`: esegue `git add`, `commit` e `push` automatico verso `https://github.com/Tiume001/testbed.git`.
- `.gitignore`: esclude file di sistema macOS (`.DS_Store`), cache Python, ambienti virtuali, `.env` e log temporanei.

---

## 1. Architettura Docker: 5 Nodi e 4 Reti (Prossimo passo)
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

---

## 2. Fase 1 Completata — `docker-compose.yml`
È stato definito il file [`docker-compose.yml`](file:///Users/mattiascarpa/Desktop/testbed/docker-compose.yml) con i 5 servizi e le 4 reti Docker:
- **Routing sui nodi intermedi**: `wan-router`, `hq-gateway` e `branch-gateway` usano `net.ipv4.ip_forward: 1` (per instradare pacchetti tra le reti) e `privileged: true` (per `tc netem`, tunnel SD-WAN e IPsec).
- **Routing sugli endpoint**: `branch-client` e `hq-server` usano `cap_add: [NET_ADMIN]` per sostituire il gateway di default Docker (`.254`) con il rispettivo gateway LAN (`.1`).
- **Gateway Docker `.254`**: ogni rete riserva `.254` al bridge Docker dell'host, lasciando `.1`, `.10`, `.20` liberi per i container.
- **Volumi `:ro`**: `entrypoint.sh`, `sdwan_agent*.sh` e `ipsec.conf` sono montati in sola lettura per poterli modificare senza ricostruire le immagini ogni volta.

---

## 3. Roadmap delle Fasi Successive (Da completare man mano)
- [x] **Fase 1 — `docker-compose.yml`**: definizione dei 5 servizi e delle 4 reti.
- [ ] **Fase 2 — `Dockerfile` ed `entrypoint.sh`**: installazione tool di rete (`iproute2`, `iputils-ping`, `strongswan`, ecc.) e configurazione del routing base (underlay).
- [ ] **Fase 3 — Emulazione WAN (`tc netem`)**: configurazione di ritardi, packet loss, banda e link down su `wan-router`.
- [ ] **Fase 4 — Scenari A e B**:
  - Scenario A: Legacy IPsec Active/Passive (`wan1_net` primario, failover su `wan2_net` solo a link down).
  - Scenario B: SD-WAN Overlay Active/Active con tunnel separati e switch automatico su violazione SLA (40 ms).
- [ ] **Fase 5 — Benchmark e raccolta dati**: cattura di 120 singoli ping (ogni `0.2 s` per `24 s`) nelle 4 finestre (`0–4 s` Baseline, `4–10 s` Brownout, `10–16 s` Down, `16–24 s` Ripristino) + campionamento `active_path`.
- [ ] **Fase 6 — Grafici (`matplotlib`)**: generazione dei 3 grafici per-ping (`delay`, `loss`, `both`).
