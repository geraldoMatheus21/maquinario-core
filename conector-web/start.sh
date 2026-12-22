#!/usr/bin/env bash
# sobe o conector web e o vigia em background (token persistente em ~/.conector-token)
set -euo pipefail

_MAQDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="${MAQUINARIO_RAIZ:-}"
if [[ -z "$RAIZ" ]]; then RAIZ="$(git -C "$_MAQDIR" rev-parse --show-superproject-working-tree 2>/dev/null || true)"; fi
if [[ -z "$RAIZ" ]]; then RAIZ="$(cd "$_MAQDIR/../.." && pwd)"; fi
TOKFILE="${CONECTOR_TOKEN_FILE:-$HOME/.conector-token}"

if [[ ! -s "$TOKFILE" ]]; then
  (umask 077; openssl rand -hex 24 > "$TOKFILE")
fi

export CONECTOR_TOKEN="$(cat "$TOKFILE")"

if ! pgrep -f "conector-web/server.mjs" >/dev/null 2>&1; then
  cd "$RAIZ"
  nohup node .maquinario/conector-web/server.mjs > /tmp/conector-web.log 2>&1 &
  echo "conector web: subindo em background (log: /tmp/conector-web.log)"
else
  echo "conector web: ja rodando"
fi

if ! pgrep -f "conector/aguardar.sh" >/dev/null 2>&1; then
  cd "$RAIZ"
  nohup bash "$RAIZ/.maquinario/conector/aguardar.sh" >> /tmp/maquinario-aguardar.log 2>&1 &
  echo "vigia: subindo em background (log: /tmp/maquinario-aguardar.log)"
else
  echo "vigia: ja rodando"
fi

echo "token: cat $TOKFILE"
