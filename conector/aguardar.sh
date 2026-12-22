#!/usr/bin/env bash
# aguardar.sh — vigia: puxa aprovacoes do GitHub e executa sozinho
set -uo pipefail

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INTERVALO="${MAQUINARIO_INTERVALO:-20}"

echo "[aguardar] vigia iniciado — intervalo ${INTERVALO}s (Ctrl+C para sair)"

while true; do
  git -C "$RAIZ" pull --ff-only --quiet >/dev/null 2>&1 || true
  ( cd "$RAIZ" && ./conector/maquinario.sh executar ) 2>&1 || true
  sleep "$INTERVALO"
done
