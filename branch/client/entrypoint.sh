#!/bin/bash
set -e

# Trova il nome dell'interfaccia di rete collegata alla LAN filiale (es. eth0)
LAN_IF=$(ip -4 -o addr show to 10.20.1.0/24 | awk '{print $2}' | head -n1)

# Rimuove la default route automatica di Docker (bridge .254)
while ip route del default 2>/dev/null; do :; done

# Imposta branch-gateway (10.20.1.1) come unico gateway verso l'esterno
ip route add default via 10.20.1.1 dev "$LAN_IF"

# Gestisce lo spegnimento pulito e tiene vivo il container
trap "exit 0" SIGTERM SIGINT
tail -f /dev/null &
wait $!