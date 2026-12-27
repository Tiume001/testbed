# Immagine base Debian leggera (senza interfaccia grafica o pacchetti inutili)
FROM debian:bookworm-slim

# Evita che apt-get chieda conferme interattive durante la build (non c'entra con il frontend web)
ENV DEBIAN_FRONTEND=noninteractive

# Aggiorna la lista pacchetti e installa solo i tool di rete essenziali:
# - iproute2: comandi ip e tc (rotte, interfacce, netem)
# - iptables: regole firewall / forwarding
# - iputils-ping: comando ping per i test RTT e perdita pacchetti
# - procps: comandi ps, pgrep, pkill per gestire i processi
# - rm -rf ...: pulisce la cache di apt per tenere l'immagine leggera
RUN apt-get update && apt-get install -y --no-install-recommends \
    iproute2 \
    iptables \
    iputils-ping \
    procps \
    && rm -rf /var/lib/apt/lists/*

# Copia lo script di avvio dal computer dentro il container
COPY entrypoint.sh /entrypoint.sh

# Rende eseguibile lo script di avvio dentro il container
RUN chmod +x /entrypoint.sh

# Esegue /entrypoint.sh automaticamente ogni volta che il container parte
ENTRYPOINT ["/entrypoint.sh"]
