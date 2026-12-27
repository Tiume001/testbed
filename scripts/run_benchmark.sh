#!/bin/bash
set -e

# Esegue i 3 test (delay, loss, both) su Scenario A (IPsec) e Scenario B (SD-WAN).
# Cattura ogni singolo ping (120 ping, 1 ogni 0.2s) e il percorso reale nel kernel,
# salvando i dataset CSV pronti per plot_results.py in results/.

BASE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RESULTS_DIR="$BASE_DIR/results"
PLOTS_DIR="$RESULTS_DIR/plots"
mkdir -p "$RESULTS_DIR" "$PLOTS_DIR"

TARGET="${1:-all}"
TARGET="${TARGET#--}"

PING_COUNT=120
PING_INTERVAL=0.2

if ! docker ps --format '{{.Names}}' | grep -q 'branch-gateway'; then
    echo "[*] Container spenti: avvio con docker compose..."
    docker compose -f "$BASE_DIR/docker-compose.yml" up -d
    sleep 3
fi

setup_scenario_a() {
    echo "[*] Preparazione Scenario A (Legacy IPsec Active/Passive)..."
    "$BASE_DIR/scripts/netem_wan.sh" reset >/dev/null
    docker exec branch-gateway pkill -f sdwan_agent.sh >/dev/null 2>&1 || true
    docker exec hq-gateway pkill -f sdwan_agent_hq.sh >/dev/null 2>&1 || true
    docker exec branch-gateway ip tunnel del sdwan-tun1 >/dev/null 2>&1 || true
    docker exec branch-gateway ip tunnel del sdwan-tun2 >/dev/null 2>&1 || true
    docker exec hq-gateway ip tunnel del sdwan-tun1 >/dev/null 2>&1 || true
    docker exec hq-gateway ip tunnel del sdwan-tun2 >/dev/null 2>&1 || true
    docker exec branch-gateway ip route del 10.10.1.0/24 >/dev/null 2>&1 || true
    docker exec hq-gateway ip route del 10.20.1.0/24 >/dev/null 2>&1 || true
    docker exec hq-gateway ipsec restart >/dev/null 2>&1 || docker exec hq-gateway ipsec start >/dev/null 2>&1 || true
    docker exec branch-gateway ipsec restart >/dev/null 2>&1 || docker exec branch-gateway ipsec start >/dev/null 2>&1 || true
    sleep 2
    docker exec branch-gateway ipsec up branch-to-hq-wan1 >/dev/null 2>&1 || true
    sleep 1
    if ! docker exec branch-client ping -c 2 -W 1 10.10.1.10 >/dev/null 2>&1; then
        echo "[ERRORE] Tunnel Scenario A non raggiungibile!"
        exit 1
    fi
}

setup_scenario_b() {
    echo "[*] Preparazione Scenario B (SD-WAN Overlay Active/Active)..."
    "$BASE_DIR/scripts/netem_wan.sh" reset >/dev/null
    "$BASE_DIR/scripts/setup_sdwan_overlay.sh" >/dev/null
    docker exec branch-gateway pkill -f sdwan_agent.sh >/dev/null 2>&1 || true
    docker exec hq-gateway pkill -f sdwan_agent_hq.sh >/dev/null 2>&1 || true
    docker exec -d branch-gateway bash -c "/usr/local/bin/sdwan_agent.sh 0.3 3 40.0 1.0"
    docker exec -d hq-gateway bash -c "/usr/local/bin/sdwan_agent_hq.sh 0.3 3 40.0 1.0"
    sleep 2.5
    if ! docker exec branch-client ping -c 2 -W 1 10.10.1.10 >/dev/null 2>&1; then
        echo "[ERRORE] Overlay Scenario B non raggiungibile!"
        exit 1
    fi
}

start_path_logger() {
    local sc="$1"
    docker exec branch-gateway pkill -f "/tmp/path_logger.sh" >/dev/null 2>&1 || true
    docker exec -i branch-gateway tee /tmp/path_logger.sh >/dev/null <<'EOF'
#!/bin/bash
mode="$1"
rm -f /tmp/path_trace.csv
while true; do
    ts=$(date +%s%3N)
    if [ "$mode" = "A" ]; then
        pol=$(ip xfrm policy 2>/dev/null || true)
        if echo "$pol" | grep -q "198.51.100.20"; then
            p="WAN1"
        elif echo "$pol" | grep -q "203.0.113.20"; then
            p="WAN2"
        else
            p="NONE"
        fi
    else
        rt=$(ip route get 10.10.1.10 2>/dev/null || true)
        if echo "$rt" | grep -q "sdwan-tun1"; then
            p="WAN1"
        elif echo "$rt" | grep -q "sdwan-tun2"; then
            p="WAN2"
        else
            p="NONE"
        fi
    fi
    echo "$ts,$p" >> /tmp/path_trace.csv
    sleep 0.15
done
EOF
    docker exec -d branch-gateway bash /tmp/path_logger.sh "$sc"
}

stop_path_logger() {
    docker exec branch-gateway pkill -f "/tmp/path_logger.sh" >/dev/null 2>&1 || true
}

apply_brownout() {
    case "$1" in
        delay) "$BASE_DIR/scripts/netem_wan.sh" delay-wan1 60ms >/dev/null ;;
        loss)  "$BASE_DIR/scripts/netem_wan.sh" loss-wan1 20% >/dev/null ;;
        both)  "$BASE_DIR/scripts/netem_wan.sh" degrade-wan1 60ms 20% >/dev/null ;;
    esac
}

run_single_capture() {
    local test_type="$1"
    local sc="$2"

    if [ "$sc" = "A" ]; then
        setup_scenario_a
    else
        setup_scenario_b
    fi

    echo "[TEST: $test_type | SCENARIO $sc] Cattura 120 ping (24s)..."
    docker exec branch-client rm -f /tmp/ping_raw.log
    start_path_logger "$sc"

    docker exec -d branch-client bash -c "ping -D -i ${PING_INTERVAL} -W 1 -c ${PING_COUNT} 10.10.1.10 > /tmp/ping_raw.log 2>&1"

    # 0s - 4s: Baseline (WAN 1 OK)
    sleep 4

    # 4s - 10s: Brownout WAN 1 (solo delay / solo loss / entrambi)
    apply_brownout "$test_type"
    sleep 6

    # 10s - 16s: Caduta linea WAN 1 (100% loss)
    T_DOWN=$(date +%s)
    "$BASE_DIR/scripts/netem_wan.sh" down-wan1 >/dev/null
    if [ "$sc" = "A" ]; then
        sleep 3
        docker exec branch-gateway ipsec stroke down-nb branch-to-hq-wan1 >/dev/null 2>&1 || true
        docker exec branch-gateway ipsec up branch-to-hq-wan2 >/dev/null 2>&1 || true
        ELAPSED=$(( $(date +%s) - T_DOWN ))
        [ "$ELAPSED" -lt 6 ] && sleep $(( 6 - ELAPSED ))
    else
        sleep 6
    fi

    # 16s - 24s: Ripristino WAN 1
    "$BASE_DIR/scripts/netem_wan.sh" reset >/dev/null
    if [ "$sc" = "A" ]; then
        sleep 1
        docker exec branch-gateway ipsec stroke down-nb branch-to-hq-wan2 >/dev/null 2>&1 || true
        docker exec branch-gateway ipsec up branch-to-hq-wan1 >/dev/null 2>&1 || true
        sleep 8
    else
        sleep 9
    fi

    for _i in $(seq 1 15); do
        if ! docker exec branch-client pgrep -f "ping -D -i ${PING_INTERVAL}" >/dev/null 2>&1; then
            break
        fi
        sleep 0.5
    done
    stop_path_logger

    docker cp branch-client:/tmp/ping_raw.log "$RESULTS_DIR/ping_${test_type}_${sc}.log" 2>/dev/null || true
    docker cp branch-gateway:/tmp/path_trace.csv "$RESULTS_DIR/path_${test_type}_${sc}.csv" 2>/dev/null || true
}

parse_test_pair() {
    local test_type="$1"
    python3 - "$RESULTS_DIR" "$test_type" "$PING_COUNT" "$PING_INTERVAL" <<'PYEOF'
import bisect
import csv
import os
import re
import sys

res_dir = sys.argv[1]
test_type = sys.argv[2]
ping_count = int(sys.argv[3])
interval = float(sys.argv[4])

out_csv = os.path.join(res_dir, f"ping_{test_type}.csv")
rows = []

for sc, label in [("A", "Scenario A (Legacy IPsec)"), ("B", "Scenario B (SD-WAN Overlay)")]:
    ping_log = os.path.join(res_dir, f"ping_{test_type}_{sc}.log")
    path_csv = os.path.join(res_dir, f"path_{test_type}_{sc}.csv")

    replies = {}
    first_ref = None
    if os.path.exists(ping_log):
        with open(ping_log, "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                m = re.search(r"\[(\d+\.\d+)\].*icmp_seq=(\d+).*time=([\d.]+)\s*ms", line)
                if m:
                    epoch_s = float(m.group(1))
                    seq = int(m.group(2))
                    rtt_ms = round(float(m.group(3)), 2)
                    replies[seq] = (epoch_s, rtt_ms)
                    if first_ref is None:
                        first_ref = (seq, epoch_s, rtt_ms)

    t0_epoch_s = None
    if first_ref is not None:
        s0, e0, r0 = first_ref
        t0_epoch_s = e0 - (r0 / 1000.0) - (s0 - 1) * interval

    path_times, path_vals = [], []
    if os.path.exists(path_csv):
        with open(path_csv, "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                parts = line.strip().split(",")
                if len(parts) == 2 and parts[0].isdigit():
                    path_times.append(int(parts[0]))
                    path_vals.append(parts[1])

    for seq in range(1, ping_count + 1):
        t_sec = round((seq - 1) * interval, 2)
        if t_sec < 4.0:
            phase = "Baseline"
        elif t_sec < 10.0:
            phase = "Brownout"
        elif t_sec < 16.0:
            phase = "Link_Down"
        else:
            phase = "Recovery"

        arrived = 1 if seq in replies else 0
        rtt_ms = replies[seq][1] if arrived else ""

        active_path = "WAN1"
        if path_times and t0_epoch_s is not None:
            if arrived:
                target_ms = int((replies[seq][0] - (replies[seq][1] / 2000.0)) * 1000)
            else:
                target_ms = int((t0_epoch_s + t_sec) * 1000)
            idx = bisect.bisect_right(path_times, target_ms) - 1
            if idx < 0:
                idx = 0
            active_path = path_vals[idx]

        rows.append({
            "seq": seq,
            "time_sec": t_sec,
            "phase": phase,
            "scenario": label,
            "arrived": arrived,
            "rtt_ms": rtt_ms,
            "active_path": active_path,
        })

with open(out_csv, "w", newline="", encoding="utf-8") as f:
    w = csv.DictWriter(f, fieldnames=["seq", "time_sec", "phase", "scenario", "arrived", "rtt_ms", "active_path"])
    w.writeheader()
    w.writerows(rows)

print(f"[OK] Salvato {out_csv} ({len(rows)} righe)")
PYEOF
}

build_summary_csv() {
    python3 - "$RESULTS_DIR" <<'PYEOF'
import csv
import os
import sys

res_dir = sys.argv[1]
summary_rows = []
tests = [("delay", "1. Solo Delay (+60ms)"), ("loss", "2. Solo Loss (20%)"), ("both", "3. Delay + Loss (+60ms, 20%)")]

for key, label in tests:
    p = os.path.join(res_dir, f"ping_{key}.csv")
    if not os.path.exists(p):
        continue
    with open(p, newline="", encoding="utf-8") as f:
        all_r = list(csv.DictReader(f))
    for sc in ("Scenario A (Legacy IPsec)", "Scenario B (SD-WAN Overlay)"):
        sr = [r for r in all_r if r["scenario"] == sc]
        if not sr:
            continue
        sent = len(sr)
        rec = [r for r in sr if r["arrived"] == "1"]
        lost = sent - len(rec)
        rtts = [float(r["rtt_ms"]) for r in rec if r["rtt_ms"] != ""]
        summary_rows.append({
            "test_key": key,
            "test_label": label,
            "scenario": sc,
            "pings_sent": sent,
            "pings_received": len(rec),
            "pings_lost": lost,
            "loss_pct": round((lost / sent) * 100.0, 1) if sent else 0.0,
            "rtt_min_ms": round(min(rtts), 2) if rtts else 0.0,
            "rtt_max_ms": round(max(rtts), 2) if rtts else 0.0,
            "brownout_lost": sum(1 for r in sr if r["phase"] == "Brownout" and r["arrived"] == "0"),
            "linkdown_lost": sum(1 for r in sr if r["phase"] == "Link_Down" and r["arrived"] == "0"),
            "wan2_pings": sum(1 for r in sr if r["active_path"] == "WAN2"),
        })

out_summary = os.path.join(res_dir, "summary_comparison.csv")
if summary_rows:
    with open(out_summary, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(summary_rows[0].keys()))
        w.writeheader()
        w.writerows(summary_rows)
    print(f"[OK] Riepilogo salvato in {out_summary}")
PYEOF
}

run_test_suite() {
    local t="$1"
    echo ""
    echo "=== TEST: $t (Scenario A vs Scenario B) ==="
    run_single_capture "$t" "A"
    run_single_capture "$t" "B"
    parse_test_pair "$t"
}

case "$TARGET" in
    delay|loss|both)
        run_test_suite "$TARGET"
        ;;
    all)
        run_test_suite "delay"
        run_test_suite "loss"
        run_test_suite "both"
        ;;
    *)
        echo "Uso: $0 {all|delay|loss|both}"
        exit 1
        ;;
esac

"$BASE_DIR/scripts/netem_wan.sh" reset >/dev/null
build_summary_csv

if [ -f "$BASE_DIR/scripts/plot_results.py" ]; then
    echo "[*] Generazione dei grafici in results/plots/..."
    if [ -x "$BASE_DIR/.venv/bin/python" ]; then
        "$BASE_DIR/.venv/bin/python" "$BASE_DIR/scripts/plot_results.py"
    else
        python3 "$BASE_DIR/scripts/plot_results.py" || echo "[WARN] Verifica che matplotlib sia installato (es. brew install python-matplotlib)."
    fi
fi

echo "=== BENCHMARK COMPLETATO! Risultati in results/ ==="
