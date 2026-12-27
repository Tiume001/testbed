#!/bin/bash
set -e

# Abilita forwarding, multi-homing (rp_filter=2) e ignora ICMP redirect
sysctl -w net.ipv4.ip_forward=1 >/dev/null || true
for f in /proc/sys/net/ipv4/conf/*/rp_filter; do echo 2 > "$f" 2>/dev/null || true; done
for f in /proc/sys/net/ipv4/conf/*/accept_redirects; do echo 0 > "$f" 2>/dev/null || true; done

# Consente il transito tra LAN e WAN e adatta l'MSS TCP ai tunnel
iptables -P FORWARD ACCEPT || true
iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu || true

# Trova le interfacce WAN 1 e WAN 2
WAN1_IF=$(ip -4 -o addr show to 198.51.100.0/24 | awk '{print $2}' | head -n1)
WAN2_IF=$(ip -4 -o addr show to 203.0.113.0/24 | awk '{print $2}' | head -n1)

# Rimuove la default route automatica di Docker
while ip route del default 2>/dev/null; do :; done

# Imposta WAN 1 (metric 10) e WAN 2 (metric 20) + rotte /32 verso branch-gateway (.20) passando da wan-router (.1)
ip route replace default via 198.51.100.1 dev "$WAN1_IF" metric 10
ip route replace 198.51.100.20/32 via 198.51.100.1 dev "$WAN1_IF"

ip route append default via 203.0.113.1 dev "$WAN2_IF" metric 20 || true
ip route replace 203.0.113.20/32 via 203.0.113.1 dev "$WAN2_IF"

# Avvia strongSwan (Scenario A - IPsec)
chmod 600 /etc/ipsec.secrets 2>/dev/null || true
ipsec start

# Spegnimento pulito e mantenimento attivo del container
trap "ipsec stop; exit 0" SIGTERM SIGINT
tail -f /dev/null &
wait $!