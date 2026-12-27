#!/bin/bash
set -e

# Prepara i due tunnel GRE + IPsec Transport Mode (Data Plane) su entrambe le WAN per lo Scenario B.

# 1. Pulisce eventuali tunnel/policy IPsec legacy dello Scenario A
docker exec branch-gateway pkill -f sdwan_agent.sh >/dev/null 2>&1 || true
docker exec hq-gateway pkill -f sdwan_agent_hq.sh >/dev/null 2>&1 || true
docker exec branch-gateway ipsec stop >/dev/null 2>&1 || true
docker exec hq-gateway ipsec stop >/dev/null 2>&1 || true
docker exec branch-gateway ip route flush table 220 >/dev/null 2>&1 || true
docker exec hq-gateway ip route flush table 220 >/dev/null 2>&1 || true
docker exec branch-gateway ip xfrm state flush >/dev/null 2>&1 || true
docker exec branch-gateway ip xfrm policy flush >/dev/null 2>&1 || true
docker exec hq-gateway ip xfrm state flush >/dev/null 2>&1 || true
docker exec hq-gateway ip xfrm policy flush >/dev/null 2>&1 || true

# 2. Ricrea le due interfacce GRE point-to-point (sdwan-tun1 su WAN 1, sdwan-tun2 su WAN 2)
docker exec branch-gateway ip tunnel del sdwan-tun1 2>/dev/null || true
docker exec branch-gateway ip tunnel del sdwan-tun2 2>/dev/null || true
docker exec hq-gateway ip tunnel del sdwan-tun1 2>/dev/null || true
docker exec hq-gateway ip tunnel del sdwan-tun2 2>/dev/null || true

# Tunnel 1 su WAN 1 (10.100.1.0/30)
docker exec branch-gateway ip tunnel add sdwan-tun1 mode gre remote 198.51.100.10 local 198.51.100.20 ttl 64
docker exec branch-gateway ip addr add 10.100.1.2/30 dev sdwan-tun1
docker exec branch-gateway ip link set sdwan-tun1 mtu 1400 up

docker exec hq-gateway ip tunnel add sdwan-tun1 mode gre remote 198.51.100.20 local 198.51.100.10 ttl 64
docker exec hq-gateway ip addr add 10.100.1.1/30 dev sdwan-tun1
docker exec hq-gateway ip link set sdwan-tun1 mtu 1400 up

# Tunnel 2 su WAN 2 (10.100.2.0/30)
docker exec branch-gateway ip tunnel add sdwan-tun2 mode gre remote 203.0.113.10 local 203.0.113.20 ttl 64
docker exec branch-gateway ip addr add 10.100.2.2/30 dev sdwan-tun2
docker exec branch-gateway ip link set sdwan-tun2 mtu 1400 up

docker exec hq-gateway ip tunnel add sdwan-tun2 mode gre remote 203.0.113.20 local 203.0.113.10 ttl 64
docker exec hq-gateway ip addr add 10.100.2.1/30 dev sdwan-tun2
docker exec hq-gateway ip link set sdwan-tun2 mtu 1400 up

# 3. Avvia strongSwan in Transport Mode sui due tunnel GRE (rimuovendo prima le policy tunnel Scenario A)
docker exec hq-gateway ipsec start >/dev/null 2>&1 || true
docker exec branch-gateway ipsec start >/dev/null 2>&1 || true
sleep 2

docker exec branch-gateway ipsec down branch-to-hq-wan1 >/dev/null 2>&1 || true
docker exec branch-gateway ipsec down branch-to-hq-wan2 >/dev/null 2>&1 || true
docker exec hq-gateway ipsec down hq-to-branch-wan1 >/dev/null 2>&1 || true
docker exec hq-gateway ipsec down hq-to-branch-wan2 >/dev/null 2>&1 || true
docker exec branch-gateway ip xfrm policy delete src 10.20.1.0/24 dst 10.10.1.0/24 dir out >/dev/null 2>&1 || true
docker exec branch-gateway ip xfrm policy delete src 10.10.1.0/24 dst 10.20.1.0/24 dir in >/dev/null 2>&1 || true
docker exec branch-gateway ip xfrm policy delete src 10.10.1.0/24 dst 10.20.1.0/24 dir fwd >/dev/null 2>&1 || true
docker exec hq-gateway ip xfrm policy delete src 10.10.1.0/24 dst 10.20.1.0/24 dir out >/dev/null 2>&1 || true
docker exec hq-gateway ip xfrm policy delete src 10.20.1.0/24 dst 10.10.1.0/24 dir in >/dev/null 2>&1 || true
docker exec hq-gateway ip xfrm policy delete src 10.20.1.0/24 dst 10.10.1.0/24 dir fwd >/dev/null 2>&1 || true

docker exec branch-gateway ipsec up sdwan-wan1 >/dev/null 2>&1 || true
docker exec branch-gateway ipsec up sdwan-wan2 >/dev/null 2>&1 || true

# 4. Rotte iniziali su WAN 1 (il Control Plane sdwan_agent potrà poi spostarle su WAN 2)
docker exec branch-gateway ip route replace 10.10.1.0/24 dev sdwan-tun1 via 10.100.1.1
docker exec hq-gateway ip route replace 10.20.1.0/24 dev sdwan-tun1 via 10.100.1.2

# 5. Verifica rapida che entrambi i tunnel rispondano in contemporanea
docker exec branch-gateway ping -c 2 -W 1 10.100.1.1 >/dev/null
docker exec branch-gateway ping -c 2 -W 1 10.100.2.1 >/dev/null
echo "[OK] Overlay SD-WAN pronto: sdwan-tun1 (WAN 1) e sdwan-tun2 (WAN 2) attivi."
