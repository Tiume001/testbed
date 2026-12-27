# Immagine base Debian leggera
FROM debian:bookworm-slim

# Evita domande interattive durante l'installazione
ENV DEBIAN_FRONTEND=noninteractive

# Installa i tool di rete base + strongSwan per i tunnel IPsec
RUN apt-get update && apt-get install -y --no-install-recommends \
    iproute2 \
    iptables \
    iputils-ping \
    procps \
    strongswan \
    strongswan-pki \
    libstrongswan-standard-plugins \
    libstrongswan-extra-plugins \
    libcharon-extra-plugins \
    kmod \
    && rm -rf /var/lib/apt/lists/*

# Copia lo script di avvio e i file di configurazione IPsec
COPY entrypoint.sh /entrypoint.sh
COPY ipsec.conf /etc/ipsec.conf
COPY ipsec.secrets /etc/ipsec.secrets

# Rende eseguibile entrypoint.sh e protegge ipsec.secrets (strongSwan richiede permessi 600)
RUN chmod +x /entrypoint.sh && chmod 600 /etc/ipsec.secrets

# Esegue /entrypoint.sh all'avvio del container
ENTRYPOINT ["/entrypoint.sh"]