#!/bin/bash
set -e

# Script minimo per controllare la qualità delle due linee WAN su wan-router via tc netem.

CONTAINER="wan-router"
WAN1_RATE="${WAN1_RATE:-100mbit}"
WAN2_RATE="${WAN2_RATE:-25mbit}"
WAN1_LIMIT="${WAN1_LIMIT:-100}"

get_wan_if() {
    docker exec "$CONTAINER" ip -4 -o addr show to "$1" | awk '{print $2}' | head -n1
}

apply_netem() {
    local iface="$1"
    local args="$2"
    docker exec "$CONTAINER" bash -c "tc qdisc del dev $iface root 2>/dev/null || true; tc qdisc add dev $iface root netem $args"
}

CMD="${1:-status}"

case "$CMD" in
    status)
        WAN1_IF=$(get_wan_if "198.51.100.0/24")
        WAN2_IF=$(get_wan_if "203.0.113.0/24")
        echo "[WAN 1 - $WAN1_IF]:"
        docker exec "$CONTAINER" tc -s qdisc show dev "$WAN1_IF" || true
        echo "[WAN 2 - $WAN2_IF]:"
        docker exec "$CONTAINER" tc -s qdisc show dev "$WAN2_IF" || true
        ;;

    reset)
        WAN1_IF=$(get_wan_if "198.51.100.0/24")
        WAN2_IF=$(get_wan_if "203.0.113.0/24")
        apply_netem "$WAN1_IF" "limit $WAN1_LIMIT delay 5ms rate $WAN1_RATE"
        apply_netem "$WAN2_IF" "delay 35ms rate $WAN2_RATE"
        echo "[OK] Baseline: WAN 1 = 5ms ($WAN1_RATE) | WAN 2 = 35ms ($WAN2_RATE)"
        ;;

    delay-wan1)
        DELAY="${2:-60ms}"
        WAN1_IF=$(get_wan_if "198.51.100.0/24")
        apply_netem "$WAN1_IF" "limit $WAN1_LIMIT delay $DELAY rate $WAN1_RATE"
        echo "[OK] WAN 1 ($WAN1_IF) -> Solo Delay: $DELAY"
        ;;

    loss-wan1)
        LOSS="${2:-20%}"
        WAN1_IF=$(get_wan_if "198.51.100.0/24")
        apply_netem "$WAN1_IF" "limit $WAN1_LIMIT delay 5ms loss $LOSS rate $WAN1_RATE"
        echo "[OK] WAN 1 ($WAN1_IF) -> Solo Loss: $LOSS"
        ;;

    degrade-wan1)
        DELAY="${2:-60ms}"
        LOSS="${3:-20%}"
        WAN1_IF=$(get_wan_if "198.51.100.0/24")
        apply_netem "$WAN1_IF" "limit $WAN1_LIMIT delay $DELAY loss $LOSS rate $WAN1_RATE"
        echo "[OK] WAN 1 ($WAN1_IF) -> Delay $DELAY + Loss $LOSS"
        ;;

    down-wan1)
        WAN1_IF=$(get_wan_if "198.51.100.0/24")
        apply_netem "$WAN1_IF" "loss 100%"
        echo "[OK] WAN 1 ($WAN1_IF) -> DOWN (100% loss)"
        ;;

    up-wan1)
        WAN1_IF=$(get_wan_if "198.51.100.0/24")
        apply_netem "$WAN1_IF" "limit $WAN1_LIMIT delay 5ms rate $WAN1_RATE"
        echo "[OK] WAN 1 ($WAN1_IF) -> UP (5ms, $WAN1_RATE)"
        ;;

    *)
        echo "Uso: $0 {status|reset|delay-wan1 [delay]|loss-wan1 [loss]|degrade-wan1 [delay] [loss]|down-wan1|up-wan1}"
        exit 1
        ;;
esac
