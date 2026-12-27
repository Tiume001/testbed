#!/bin/bash
set -e

# Abilita forwarding e impedisce ai gateway di aggirare wan-router (send_redirects=0)
sysctl -w net.ipv4.ip_forward=1 >/dev/null || true
for f in /proc/sys/net/ipv4/conf/*/rp_filter; do echo 2 > "$f" 2>/dev/null || true; done
for f in /proc/sys/net/ipv4/conf/*/send_redirects; do echo 0 > "$f" 2>/dev/null || true; done

# Consente il passaggio dei pacchetti attraverso il router
iptables -P FORWARD ACCEPT || true

# Rimuove la default route automatica di Docker
while ip route del default 2>/dev/null; do :; done

# Trova le interfacce WAN 1 e WAN 2
WAN1_IF=$(ip -4 -o addr show to 198.51.100.0/24 | awk '{print $2}' | head -n1)
WAN2_IF=$(ip -4 -o addr show to 203.0.113.0/24 | awk '{print $2}' | head -n1)

# Applica il profilo baseline su WAN 1 (veloce: 5ms + 5ms ≈ 10ms RTT, 100 Mbit/s)
tc qdisc del dev "$WAN1_IF" root 2>/dev/null || true
tc qdisc add dev "$WAN1_IF" root netem limit 100 delay 5ms rate 100mbit

# Applica il profilo baseline su WAN 2 (lenta: 35ms + 35ms ≈ 70ms RTT, 25 Mbit/s)
tc qdisc del dev "$WAN2_IF" root 2>/dev/null || true
tc qdisc add dev "$WAN2_IF" root netem delay 35ms rate 25mbit

# Tiene vivo il container
trap "exit 0" SIGTERM SIGINT
tail -f /dev/null &
wait $!