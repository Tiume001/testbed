#!/bin/bash
set -u

cd "$(dirname "$0")/.." || exit 1

echo "========================================"
echo "  Spegnimento e Pulizia Testbed"
echo "========================================"

if ! command -v docker >/dev/null 2>&1; then
    echo "Errore: Docker non trovato."
    read -r -p "Premi Invio per chiudere..."
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    echo "Docker non è in esecuzione: nessun container attivo da spegnere."
    read -r -p "Premi Invio per chiudere..."
    exit 0
fi

if [ -f "compose.yaml" ] || [ -f "compose.yml" ] || [ -f "docker-compose.yaml" ] || [ -f "docker-compose.yml" ]; then
    echo "Arresto e rimozione di container e reti..."
    if docker compose down --remove-orphans; then
        echo ""
        echo "Tutti i nodi e le reti del testbed sono stati spenti."
    else
        echo ""
        echo "Errore durante lo spegnimento dei container."
        read -r -p "Premi Invio per chiudere..."
        exit 1
    fi
else
    echo "Nessun file compose trovato in questa cartella."
fi

read -r -p "Premi Invio per chiudere..."
