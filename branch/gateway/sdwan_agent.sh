#!/bin/bash
# Agente SD-WAN (Branch Gateway): misura di continuo RTT e packet loss sui due tunnel
# e sposta la rotta verso HQ (10.10.1.0/24) su WAN 2 appena WAN 1 viola la soglia SLA.

PROBE_INTERVAL="${1:-0.3}"       # Intervallo tra una sonda e la successiva (secondi)
HYSTERESIS_TARGET="${2:-3}"      # Numero di sonde sane consecutive prima di tornare su WAN 1
SLA_MAX_RTT="${3:-40.0}"         # Soglia massima RTT su WAN 1 (ms)
SLA_MAX_LOSS="${4:-1.0}"         # Soglia massima packet loss su WAN 1 (%)
LOSS_WINDOW="${LOSS_WINDOW:-10}" # Finestra mobile sugli ultimi N ping di controllo

CURRENT_PATH="WAN1"
STABLE_WAN1_COUNT=0
declare -a WIN1=()
declare -a WIN2=()
CONSEC_LOSS1=0
CONSEC_LOSS2=0

# Rotta iniziale: tutto il traffico verso HQ passa da WAN 1 (sdwan-tun1)
ip route replace 10.10.1.0/24 dev sdwan-tun1 via 10.100.1.1 2>/dev/null || true

trap "exit 0" SIGTERM SIGINT

calc_window_loss() {
    local -n arr=$1
    local count=${#arr[@]}
    if [ "$count" -eq 0 ]; then
        echo "0.0"
        return
    fi
    local lost=0
    for v in "${arr[@]}"; do
        lost=$((lost + v))
    done
    awk -v l="$lost" -v c="$count" 'BEGIN { printf "%.1f", (l / c) * 100.0 }'
}

while true; do
    # 1. Sonde parallele sui due tunnel GRE (timeout 0.45s per reagire in meno di 1 secondo)
    ping -c 1 -W 0.45 -I sdwan-tun1 10.100.1.1 > /tmp/sdwan_p1.out 2>&1 &
    PID1=$!
    ping -c 1 -W 0.45 -I sdwan-tun2 10.100.2.1 > /tmp/sdwan_p2.out 2>&1 &
    PID2=$!
    wait $PID1 2>/dev/null || true
    wait $PID2 2>/dev/null || true

    # 2. Estrae RTT e aggiorna finestra di loss per WAN 1
    RTT1=$(awk -F/ '/rtt/ {print $5}' /tmp/sdwan_p1.out 2>/dev/null || true)
    if [ -z "$RTT1" ]; then
        RTT1="999.0"
        WIN1+=(1)
        CONSEC_LOSS1=$((CONSEC_LOSS1 + 1))
    else
        WIN1+=(0)
        CONSEC_LOSS1=0
    fi
    [ "${#WIN1[@]}" -gt "$LOSS_WINDOW" ] && WIN1=("${WIN1[@]:1}")
    LOSS1=$(calc_window_loss WIN1)

    # 3. Estrae RTT e aggiorna finestra di loss per WAN 2
    RTT2=$(awk -F/ '/rtt/ {print $5}' /tmp/sdwan_p2.out 2>/dev/null || true)
    if [ -z "$RTT2" ]; then
        RTT2="999.0"
        WIN2+=(1)
        CONSEC_LOSS2=$((CONSEC_LOSS2 + 1))
    else
        WIN2+=(0)
        CONSEC_LOSS2=0
    fi
    [ "${#WIN2[@]}" -gt "$LOSS_WINDOW" ] && WIN2=("${WIN2[@]:1}")
    LOSS2=$(calc_window_loss WIN2)

    # 4. Verifica se WAN 1 e WAN 2 rispettano i criteri SLA
    SLA1_OK=$(awk -v rtt="$RTT1" -v max_r="$SLA_MAX_RTT" -v loss="$LOSS1" -v max_l="$SLA_MAX_LOSS" -v cl="$CONSEC_LOSS1" \
        'BEGIN { if (rtt < 900 && rtt < max_r && loss <= max_l && cl == 0) print 1; else print 0 }')

    SLA2_OK=$(awk -v rtt="$RTT2" -v loss="$LOSS2" -v cl="$CONSEC_LOSS2" \
        'BEGIN { if (rtt < 900 && loss <= 5.0 && cl < 2) print 1; else print 0 }')

    # 5. Decisione di steering (cambio percorso solo tramite rotta kernel)
    if [ "$CURRENT_PATH" = "WAN1" ] && [ "$SLA1_OK" -eq 0 ]; then
        SHOULD_SWITCH=$(awk -v ok2="$SLA2_OK" -v l1="$LOSS1" -v l2="$LOSS2" -v r1="$RTT1" -v r2="$RTT2" \
            'BEGIN { if (ok2 == 1 || l2 < l1 || (l2 == l1 && r2 < r1)) print 1; else print 0 }')
        if [ "$SHOULD_SWITCH" -eq 1 ]; then
            ip route replace 10.10.1.0/24 dev sdwan-tun2 via 10.100.2.1
            CURRENT_PATH="WAN2"
            STABLE_WAN1_COUNT=0
            echo "[$(date +'%T.%3N')] [SD-WAN BRANCH] SLA violata su WAN 1 (RTT=${RTT1}ms, Loss=${LOSS1}%) -> Switch su WAN 2"
        fi
    elif [ "$CURRENT_PATH" = "WAN2" ] && [ "$SLA1_OK" -eq 1 ]; then
        STABLE_WAN1_COUNT=$((STABLE_WAN1_COUNT + 1))
        if [ "$STABLE_WAN1_COUNT" -ge "$HYSTERESIS_TARGET" ]; then
            ip route replace 10.10.1.0/24 dev sdwan-tun1 via 10.100.1.1
            CURRENT_PATH="WAN1"
            STABLE_WAN1_COUNT=0
            echo "[$(date +'%T.%3N')] [SD-WAN BRANCH] WAN 1 stabile per ${HYSTERESIS_TARGET} sonde -> Ripristino su WAN 1"
        fi
    elif [ "$CURRENT_PATH" = "WAN2" ] && [ "$SLA1_OK" -eq 0 ]; then
        STABLE_WAN1_COUNT=0
        if [ "$SLA2_OK" -eq 0 ] && [ "$CONSEC_LOSS2" -ge 2 ] && [ "$CONSEC_LOSS1" -eq 0 ]; then
            ip route replace 10.10.1.0/24 dev sdwan-tun1 via 10.100.1.1
            CURRENT_PATH="WAN1"
            echo "[$(date +'%T.%3N')] [SD-WAN BRANCH] WAN 2 giu -> Fallback su WAN 1"
        fi
    fi

    sleep "$PROBE_INTERVAL"
done
