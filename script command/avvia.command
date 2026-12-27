#!/bin/bash
set -u

cd "$(dirname "$0")/.." || exit 1

echo "========================================"
echo "  Avvio Docker e Nodi del Testbed"
echo "========================================"

if ! command -v docker >/dev/null 2>&1; then
    echo "Errore: Docker non trovato. Installa Docker Desktop prima di continuare."
    read -r -p "Premi Invio per chiudere..."
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    echo "Docker non è attivo. Avvio di Docker Desktop in corso..."
    open -a Docker

    MAX_WAIT=90
    WAITED=0
    while ! docker info >/dev/null 2>&1; do
        if [ "$WAITED" -ge "$MAX_WAIT" ]; then
            echo ""
            echo "Errore: timeout nell'avvio di Docker Desktop."
            read -r -p "Premi Invio per chiudere..."
            exit 1
        fi
        printf "."
        sleep 2
        WAITED=$((WAITED + 2))
    done
    echo ""
    echo "Docker è pronto!"
fi

if [ ! -f "compose.yaml" ] && [ ! -f "compose.yml" ] && [ ! -f "docker-compose.yaml" ] && [ ! -f "docker-compose.yml" ]; then
    echo "Nessun file compose (docker-compose.yml / compose.yaml) trovato in:"
    pwd
    echo "Aggiungi il tuo file Docker Compose e rilancia avvia.command."
    read -r -p "Premi Invio per chiudere..."
    exit 1
fi

echo "Avvio dei container/nodi..."
if docker compose up -d --build; then
    echo ""
    echo "Stato dei nodi:"
    docker compose ps
    echo ""
    echo "Testbed avviato correttamente."
else
    echo ""
    echo "Errore durante l'avvio dei container."
    read -r -p "Premi Invio per chiudere..."
    exit 1
fi

read -r -p "Premi Invio per chiudere..."
