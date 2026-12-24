#!/usr/bin/env bash
# aguardar.sh — vigia: puxa aprovacoes do GitHub e executa sozinho
set -uo pipefail

_MAQDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="${MAQUINARIO_RAIZ:-}"
if [[ -z "$RAIZ" ]]; then RAIZ="$(git -C "$_MAQDIR" rev-parse --show-superproject-working-tree 2>/dev/null || true)"; fi
if [[ -z "$RAIZ" ]]; then RAIZ="$(cd "$_MAQDIR/../.." && pwd)"; fi
INTERVALO="${MAQUINARIO_INTERVALO:-20}"

echo "[aguardar] vigia iniciado — intervalo ${INTERVALO}s (Ctrl+C para sair)"

while true; do
  git -C "$RAIZ" pull --ff-only --quiet >/dev/null 2>&1 || true
  ( cd "$RAIZ" && if [[ -x .maquinario/conector/maquinario.sh ]]; then .maquinario/conector/maquinario.sh executar; else ./conector/maquinario.sh executar; fi ) 2>&1 || true
  sleep "$INTERVALO"
done
