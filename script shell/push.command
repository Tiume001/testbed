#!/bin/bash
set -u

cd "$(dirname "$0")/.." || exit 1

echo "========================================"
echo "  Push Automatico su GitHub"
echo "========================================"

if ! command -v git >/dev/null 2>&1; then
    echo "Errore: git non trovato."
    read -r -p "Premi Invio per chiudere..."
    exit 1
fi

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "Repository Git non inizializzato. Eseguo git init..."
    git init
    git branch -M main
fi

DEFAULT_REPO="https://github.com/Tiume001/testbed.git"

if ! git remote get-url origin >/dev/null 2>&1; then
    echo "Configuro il remote 'origin' su $DEFAULT_REPO..."
    git remote add origin "$DEFAULT_REPO"
fi

BRANCH=$(git symbolic-ref --short HEAD 2>/dev/null || echo "main")

echo ""
echo "Stato attuale:"
git status -s

git add -A

if git diff --cached --quiet; then
    echo "Nessuna nuova modifica da committare."
else
    DEFAULT_MSG="Aggiornamento testbed $(date '+%Y-%m-%d %H:%M')"
    read -r -p "Messaggio commit [Invio per '$DEFAULT_MSG']: " COMMIT_MSG
    COMMIT_MSG=${COMMIT_MSG:-$DEFAULT_MSG}

    if ! git commit -m "$COMMIT_MSG"; then
        echo "Errore durante il commit (verifica git user.name e user.email)."
        read -r -p "Premi Invio per chiudere..."
        exit 1
    fi
fi

echo ""
echo "Push sul branch '$BRANCH' verso origin..."
if git push -u origin "$BRANCH"; then
    echo ""
    echo "Push completato con successo!"
else
    echo ""
    echo "Errore durante il push su GitHub."
    read -r -p "Premi Invio per chiudere..."
    exit 1
fi

read -r -p "Premi Invio per chiudere..."
