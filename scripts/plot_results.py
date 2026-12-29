#!/usr/bin/env python3
"""
scripts/plot_results.py
Genera i 3 grafici per-ping (PNG + PDF) in results/plots/:
  1. grafico1_solo_delay     (Brownout = +60 ms delay su WAN 1)
  2. grafico2_solo_loss      (Brownout = 20% packet loss su WAN 1)
  3. grafico3_delay_e_loss   (Brownout = +60 ms delay + 20% loss su WAN 1)

Ogni grafico mostra in modo immediato:
  - Chi invia e chi riceve (branch-client 10.20.1.10 -> hq-server 10.10.1.10)
  - Le 4 fasi temporali (Baseline, Brownout, Caduta WAN 1, Ripristino)
  - Ogni singolo ping i-esimo (RTT esatto in ms o X rossa se perso)
  - La WAN utilizzata istante per istante (WAN 1 veloce vs WAN 2 lenta vs DOWN)
  - Il riepilogo pacchetti inviati, ricevuti e persi (%)
"""

import csv
import os
import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.patches as mpatches
from matplotlib.lines import Line2D

plt.rcParams.update({
    "font.family": "DejaVu Sans",
    "font.size": 10,
    "axes.labelsize": 10.5,
    "axes.titlesize": 11.5,
    "xtick.labelsize": 9,
    "ytick.labelsize": 9,
    "legend.fontsize": 8.8,
    "figure.titlesize": 13.0,
    "axes.grid": True,
    "grid.alpha": 0.28,
    "grid.linestyle": "--",
    "pdf.fonttype": 42,
    "ps.fonttype": 42,
})

BASE_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
RESULTS_DIR = os.path.join(BASE_DIR, "results")
PLOTS_DIR = os.path.join(RESULTS_DIR, "plots")
os.makedirs(PLOTS_DIR, exist_ok=True)

COLOR_WAN1 = "#0284c7"   # Blu: WAN 1 veloce (FTTH 100 Mbit, ~10 ms)
COLOR_WAN2 = "#d97706"   # Arancio: WAN 2 lenta (FTTC 25 Mbit, ~70 ms)
COLOR_NONE = "#dc2626"   # Rosso: nessun tunnel / ping perso


# Funzione 1: legge il CSV di un test (delay, loss oppure both) e separa i ping in due liste:
# rows_a (Scenario A - Legacy IPsec) e rows_b (Scenario B - SD-WAN).
def load_ping_csv(csv_path):
    """Carica i singoli ping dal file CSV separandoli per Scenario A e Scenario B."""
    if not os.path.exists(csv_path):
        return None
    rows_a, rows_b = [], []
    with open(csv_path, "r", encoding="utf-8", newline="") as f:
        for r in csv.DictReader(f):
            item = {
                "seq": int(r["seq"]),
                "time_sec": float(r["time_sec"]),
                "arrived": int(r["arrived"]) == 1,
                "rtt_ms": float(r["rtt_ms"]) if r["rtt_ms"] != "" else None,
                "active_path": r["active_path"],
            }
            if "Scenario A" in r["scenario"]:
                rows_a.append(item)
            else:
                rows_b.append(item)
    return (rows_a, rows_b) if (rows_a or rows_b) else None


# Funzione 2: unisce i ping consecutivi che usano la stessa WAN (WAN1, WAN2 o NONE)
# in blocchi continui (inizio, fine, percorso), usati per disegnare la barra colorata sotto al grafico.
def compute_path_segments(rows):
    """Raggruppa campioni contigui sullo stesso active_path per disegnare la barra inferiore."""
    if not rows:
        return []
    segs = []
    cur_path = rows[0]["active_path"]
    start_t = rows[0]["time_sec"]
    for r in rows[1:]:
        if r["active_path"] != cur_path:
            segs.append((start_t, r["time_sec"], cur_path))
            cur_path = r["active_path"]
            start_t = r["time_sec"]
    segs.append((start_t, rows[-1]["time_sec"] + 0.2, cur_path))
    return segs


# Funzione 3: disegna un singolo pannello (quello superiore per Scenario A o quello inferiore per Scenario B).
# Mostra le 4 fasi temporali, la soglia/riferimento a 40 ms, le regole esplicite di switch,
# la barra della WAN attiva in basso, ogni singolo ping e le annotazioni nei punti di cambio collegamento.
def draw_scenario_panel(
    ax,
    rows,
    title,
    rules_text,
    accent_color,
    brownout_label,
    y_top,
    is_sdwan,
    switch_to_wan2_note,
    switch_to_wan1_note=None,
):
    """Disegna un pannello completo per uno scenario (fasi, regole esplicite, punti RTT, ping persi, barra WAN)."""
    # Sfondo colorato delle 4 fasi temporali
    ax.axvspan(0.0, 4.0, color="#f8fafc", alpha=0.8, zorder=0)
    ax.axvspan(4.0, 10.0, color="#fef3c7", alpha=0.42, zorder=0)
    ax.axvspan(10.0, 16.0, color="#ffe4e6", alpha=0.48, zorder=0)
    ax.axvspan(16.0, 24.0, color="#ecfdf5", alpha=0.42, zorder=0)

    for xv in (4.0, 10.0, 16.0):
        ax.axvline(xv, color="#475569", linestyle="--", linewidth=1.1, zorder=1)

    # Fascia superiore per i ping persi e fascia inferiore per la barra WAN 1 / WAN 2 / DOWN
    lost_y = y_top * 0.88
    band_lost_bottom = y_top * 0.80
    strip_bottom = -y_top * 0.15
    strip_top = -y_top * 0.03

    ax.axhspan(band_lost_bottom, y_top, color="#fee2e2", alpha=0.35, zorder=1)
    ax.axhline(band_lost_bottom, color="#fca5a5", linestyle="-", linewidth=0.8, zorder=1)
    ax.text(0.25, y_top * 0.945, "PING PERSI (Timeout / Non arrivati)",
            fontsize=7.8, fontweight="bold", color="#991b1b", va="center", zorder=4)

    # Soglia SLA 40 ms (attiva in Scenario B, solo riferimento visivo in Scenario A)
    if is_sdwan:
        ax.axhline(40.0, color="#b91c1c", linestyle=":", linewidth=1.4, zorder=2)
        ax.text(0.25, 42.5, "Soglia SLA RTT < 40 ms (trigger switch)",
                fontsize=7.8, fontweight="bold", color="#991b1b", ha="left", va="bottom", zorder=4)
    else:
        ax.axhline(40.0, color="#64748b", linestyle=":", linewidth=1.1, alpha=0.75, zorder=2)
        ax.text(0.25, 42.5, "Riferimento 40 ms (non monitorato da IPsec)",
                fontsize=7.6, color="#475569", ha="left", va="bottom", zorder=4)
    ax.axhline(0.0, color="#334155", linewidth=0.9, zorder=2)

    # Barra inferiore continua: mostra quale WAN era attiva istante per istante
    segments = compute_path_segments(rows)
    path_colors = {"WAN1": COLOR_WAN1, "WAN2": COLOR_WAN2, "NONE": COLOR_NONE}
    path_labels = {"WAN1": "WAN 1 (Veloce)", "WAN2": "WAN 2 (Lenta)", "NONE": "DOWN"}
    for t0, t1, p in segments:
        ax.axvspan(t0, t1, ymin=0.0, ymax=0.105, color=path_colors.get(p, COLOR_NONE), alpha=0.88, zorder=3)
        if (t1 - t0) >= 1.5:
            ax.text((t0 + t1) / 2.0, (strip_bottom + strip_top) / 2.0,
                    path_labels.get(p, p), color="white", fontsize=7.8, fontweight="bold",
                    ha="center", va="center", zorder=4)

    # Ogni singolo ping i-esimo (nessuna media)
    arr_w1 = [r for r in rows if r["arrived"] and r["active_path"] == "WAN1"]
    arr_w2 = [r for r in rows if r["arrived"] and r["active_path"] == "WAN2"]
    arr_oth = [r for r in rows if r["arrived"] and r["active_path"] not in ("WAN1", "WAN2")]
    lost_rows = [r for r in rows if not r["arrived"]]

    for group, col in ((arr_w1, COLOR_WAN1), (arr_w2, COLOR_WAN2), (arr_oth, "#64748b")):
        if not group:
            continue
        xs = [r["time_sec"] for r in group]
        ys = [min(r["rtt_ms"], band_lost_bottom - 3.0) for r in group]
        ax.vlines(xs, 0.0, ys, colors=col, linewidth=1.0, alpha=0.42, zorder=3)
        ax.scatter(xs, ys, color=col, s=22, edgecolors="white", linewidths=0.4, zorder=4)

    if lost_rows:
        lxs = [r["time_sec"] for r in lost_rows]
        ax.vlines(lxs, 0.0, band_lost_bottom, colors=COLOR_NONE, linewidth=0.7, linestyle=":", alpha=0.45, zorder=2)
        ax.scatter(lxs, [lost_y] * len(lxs), marker="X", color=COLOR_NONE,
                   s=46, linewidths=0.6, edgecolors="#7f1d1d", zorder=5)

    # Annotazioni esplicite nei punti in cui avviene il cambio collegamento
    wan2_segs = [s for s in segments if s[2] == "WAN2"]
    if wan2_segs and switch_to_wan2_note:
        t_sw2, t_end2, _ = wan2_segs[0]
        box_bg = "#fff7ed" if is_sdwan else "#f8fafc"
        box_ec = "#c2410c" if is_sdwan else "#475569"
        txt_col = "#9a3412" if is_sdwan else "#334155"
        if is_sdwan:
            # In Scenario B il cambio avviene in Brownout (~4.4-6.2s): box nell'area libera sopra i punti WAN 2
            ax.annotate(
                f"{switch_to_wan2_note}\n(t = {t_sw2:.1f} s)",
                xy=(t_sw2, 79.0),
                xytext=(min(t_sw2 + 2.3, 8.6), band_lost_bottom * 0.71),
                ha="center", va="center",
                fontsize=7.6, fontweight="bold", color=txt_col,
                bbox=dict(boxstyle="round,pad=0.28", fc=box_bg, ec=box_ec, lw=0.9, alpha=0.95),
                arrowprops=dict(arrowstyle="->", color=box_ec, lw=1.1, connectionstyle="arc3,rad=-0.15"),
                zorder=6,
            )
        else:
            # In Scenario A il cambio avviene in Link_Down (~13.4s)
            ax.annotate(
                f"{switch_to_wan2_note}\n(t = {t_sw2:.1f} s)",
                xy=(t_sw2, 81.0),
                xytext=(min(t_sw2 + 1.4, 15.1), band_lost_bottom * 0.70),
                ha="center", va="center",
                fontsize=7.4, fontweight="bold", color=txt_col,
                bbox=dict(boxstyle="round,pad=0.26", fc=box_bg, ec=box_ec, lw=0.9, alpha=0.95),
                arrowprops=dict(arrowstyle="->", color=box_ec, lw=1.0, connectionstyle="arc3,rad=-0.12"),
                zorder=6,
            )

        if is_sdwan and switch_to_wan1_note and t_end2 < 23.5:
            ax.annotate(
                f"{switch_to_wan1_note}\n(t = {t_end2:.1f} s)",
                xy=(t_end2, 16.0),
                xytext=(min(t_end2 + 0.6, 21.8), band_lost_bottom * 0.64),
                ha="center", va="center",
                fontsize=7.4, fontweight="bold", color="#0369a1",
                bbox=dict(boxstyle="round,pad=0.26", fc="#f0f9ff", ec="#0284c7", lw=0.9, alpha=0.95),
                arrowprops=dict(arrowstyle="->", color="#0284c7", lw=1.0, connectionstyle="arc3,rad=0.15"),
                zorder=6,
            )

    # Conteggio chiaro inviati vs ricevuti vs persi
    sent = len(rows)
    rec = sent - len(lost_rows)
    lost_n = len(lost_rows)
    pct = (lost_n / sent * 100.0) if sent else 0.0
    stats_txt = f"Inviati: {sent}  |  Ricevuti: {rec}  |  Persi: {lost_n} ({pct:.1f}%)"
    ax.text(23.75, y_top * 0.945, stats_txt, fontsize=8.3, fontweight="bold",
            color="#0f172a", ha="right", va="center",
            bbox=dict(boxstyle="round,pad=0.25", fc="white", ec="#cbd5e1", alpha=0.92), zorder=5)

    # Etichette delle 4 fasi
    phase_y = band_lost_bottom * 0.90
    phase_box = dict(boxstyle="round,pad=0.2", fc="white", ec="none", alpha=0.75)
    ax.text(2.0, phase_y, "Baseline\n(WAN 1 OK)", ha="center", va="center",
            fontsize=8.0, color="#334155", fontweight="bold", bbox=phase_box, zorder=5)
    ax.text(7.0, phase_y, f"Brownout WAN 1\n({brownout_label})", ha="center", va="center",
            fontsize=8.0, color="#92400e", fontweight="bold", bbox=phase_box, zorder=5)
    ax.text(13.0, phase_y, "Caduta Linea WAN 1\n(100% Loss)", ha="center", va="center",
            fontsize=8.0, color="#991b1b", fontweight="bold", bbox=phase_box, zorder=5)
    ax.text(20.0, phase_y, "Ripristino\n(WAN 1 OK)", ha="center", va="center",
            fontsize=8.0, color="#065f46", fontweight="bold", bbox=phase_box, zorder=5)

    # Titolo pannello + riga esplicita delle regole di switch
    ax.set_title(title, loc="left", fontweight="bold", color=accent_color, pad=18)
    ax.text(0.0, 1.015, rules_text, transform=ax.transAxes,
            fontsize=8.2, color="#1e293b", ha="left", va="bottom",
            bbox=dict(boxstyle="round,pad=0.22", fc="#f1f5f9", ec="#cbd5e1", lw=0.7),
            zorder=6)

    ax.set_ylabel("RTT Singolo Ping [ms]")
    ax.set_xlim(-0.2, 24.0)
    ax.set_ylim(strip_bottom, y_top)
    ax.set_yticks([t for t in range(0, int(band_lost_bottom) + 1, 25)])


# Funzione 4: crea l'intera figura di un esperimento (pannello Scenario A sopra + Scenario B sotto),
# aggiunge titolo, legenda e asse X con sorgente/destinazione, e salva i file .png e .pdf in results/plots/.
def plot_single_experiment(test_key, stem, main_title, brownout_label, switch_note_b, y_top=200.0):
    """Genera e salva i grafici PNG e PDF per un singolo test (delay, loss oppure both)."""
    csv_path = os.path.join(RESULTS_DIR, f"ping_{test_key}.csv")
    loaded = load_ping_csv(csv_path)
    if loaded is None:
        print(f"[SKIP] {csv_path} non trovato.")
        return
    rows_a, rows_b = loaded

    all_rtts = [r["rtt_ms"] for r in (rows_a + rows_b) if r["rtt_ms"] is not None]
    if all_rtts:
        y_top = max(y_top, round((max(all_rtts) * 1.75) / 25.0) * 25.0)

    fig, (ax_a, ax_b) = plt.subplots(2, 1, figsize=(12.2, 9.0), sharex=True, sharey=True)

    draw_scenario_panel(
        ax_a, rows_a,
        "SCENARIO A — Legacy IPsec (Active/Passive · Failover solo su Link Down)",
        "Regola switch: solo caduta totale WAN 1 (100% loss / DPD)  ·  Nessuna soglia SLA su Delay o Loss parziale",
        "#c2410c", brownout_label, y_top,
        is_sdwan=False,
        switch_to_wan2_note="Failover → WAN 2\n(solo dopo Link Down)",
    )
    draw_scenario_panel(
        ax_b, rows_b,
        "SCENARIO B — SD-WAN Overlay (Active/Active · Sonde ogni 0.3 s, finestra 10 sonde)",
        "Switch → WAN 2: RTT ≥ 40 ms OPPURE Loss > 1% (≥1/10 sonde)  |  Rientro → WAN 1: RTT < 40 ms & 0% loss (10 sonde) + 3 sonde sane",
        "#0369a1", brownout_label, y_top,
        is_sdwan=True,
        switch_to_wan2_note=switch_note_b,
        switch_to_wan1_note="Rientro → WAN 1\n(10 sonde 0% loss + 3 sane)",
    )

    ax_b.set_xlabel(
        "Tempo [secondi] · Traffico: branch-client (10.20.1.10) → hq-server (10.10.1.10) "
        "(120 ping, 1 ogni 0.2 s)"
    )
    ax_b.set_xticks(range(0, 25, 2))

    legend_handles = [
        Line2D([0], [0], marker="o", color="w", markerfacecolor=COLOR_WAN1, markersize=7,
               label="Ping arrivato via WAN 1 (Veloce · 100 Mbit, ~10 ms)"),
        Line2D([0], [0], marker="o", color="w", markerfacecolor=COLOR_WAN2, markersize=7,
               label="Ping arrivato via WAN 2 (Lenta · 25 Mbit, ~70 ms)"),
        Line2D([0], [0], marker="X", color="w", markerfacecolor=COLOR_NONE, markeredgecolor="#7f1d1d", markersize=8,
               label="Ping PERSO (Non arrivato)"),
        mpatches.Patch(color=COLOR_NONE, label="Nessun tunnel attivo (Transitorio Down)"),
    ]
    fig.legend(handles=legend_handles, loc="upper center", bbox_to_anchor=(0.5, 0.942),
               ncol=2, frameon=True, facecolor="white", edgecolor="#cbd5e1")

    fig.suptitle(main_title, fontweight="bold", y=0.985)
    plt.tight_layout(rect=[0, 0, 1, 0.88])
    fig.subplots_adjust(hspace=0.28)

    p_png = os.path.join(PLOTS_DIR, f"{stem}.png")
    p_pdf = os.path.join(PLOTS_DIR, f"{stem}.pdf")
    fig.savefig(p_png, dpi=300, bbox_inches="tight")
    fig.savefig(p_pdf, bbox_inches="tight")
    plt.close(fig)
    print(f"[OK] Salvato: {p_png} e {p_pdf}")


# Funzione 5: punto di ingresso dello script. Chiama plot_single_experiment per tutti e 3 i test richiesti.
def main():
    """Avvia la generazione dei 3 grafici per-ping (Solo Delay, Solo Loss, Delay + Loss)."""
    print("=== Generazione dei 3 Grafici Per-Ping (Delay, Loss, Entrambi) ===")
    plot_single_experiment(
        "delay",
        "grafico1_solo_delay",
        "Test 1 — Solo Delay (+60 ms su WAN 1): Confronto Singoli Ping Scenario A vs Scenario B",
        "Solo Delay +60 ms",
        "Switch → WAN 2\nTrigger: RTT ≥ 40 ms",
        y_top=225.0,
    )
    plot_single_experiment(
        "loss",
        "grafico2_solo_loss",
        "Test 2 — Solo Packet Loss (20% su WAN 1): Confronto Singoli Ping Scenario A vs Scenario B",
        "Solo Loss 20%",
        "Switch → WAN 2\nTrigger: Loss > 1% (≥1/10 sonde)",
        y_top=205.0,
    )
    plot_single_experiment(
        "both",
        "grafico3_delay_e_loss",
        "Test 3 — Delay + Packet Loss (+60 ms, 20% su WAN 1): Confronto Singoli Ping Scenario A vs Scenario B",
        "Delay +60 ms & Loss 20%",
        "Switch → WAN 2\nTrigger: RTT ≥ 40 ms & Loss > 1%",
        y_top=225.0,
    )


if __name__ == "__main__":
    main()
