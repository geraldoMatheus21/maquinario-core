#!/usr/bin/env bash
# maquinario.sh — conector CLI do Maquinário Binário
set -euo pipefail
shopt -s nullglob

_MAQDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="${MAQUINARIO_RAIZ:-}"
if [[ -z "$RAIZ" ]]; then RAIZ="$(git -C "$_MAQDIR" rev-parse --show-superproject-working-tree 2>/dev/null || true)"; fi
if [[ -z "$RAIZ" ]]; then RAIZ="$(cd "$_MAQDIR/../.." && pwd)"; fi
FILA="$RAIZ/fila"
APROVACOES="$RAIZ/aprovacoes"
RESULTADOS="$RAIZ/resultados"
SCRIPTS="$RAIZ/scripts"
SANDBOX="$RAIZ/sandbox"
LOGS="$RAIZ/logs"
TIMEOUT_SEG="${MAQUINARIO_TIMEOUT:-120}"

erro() { printf 'erro: %s\n' "$*" >&2; exit 1; }
agora() { date '+%Y-%m-%dT%H:%M:%S%z'; }
sha_de() { sed -e 's/\r$//' "$1" | sha256sum | awk '{print $1}'; }

for d in "$FILA" "$APROVACOES" "$RESULTADOS" "$SCRIPTS" "$SANDBOX" "$LOGS"; do mkdir -p "$d"; done
command -v jq >/dev/null 2>&1 || erro "falta jq — rode: sudo apt-get install -y jq"

uso() {
  cat <<'TXT'
Uso: ./conector/maquinario.sh <comando>

  init                                     cria pastas de estado + .gitignore
  registrar <arquivo.sh> "<descricao>"   cria um pedido de aprovacao
  listar                                  mostra a fila
  ver <id>                                mostra o script e o sha256
  aprovar <id>                            aprova pelo terminal (uso local)
  rejeitar <id> [motivo]                  rejeita
  executar                                executa os pedidos aprovados
  status                                  resumo por status
TXT
}

GUARDAS=(
  'sudo'
  'rm[[:space:]]+-[a-zA-Z]*r[a-zA-Z]*f?[a-zA-Z]*[[:space:]]+/'
  '(curl|wget)[^|]*\|[[:space:]]*(ba|z)?sh'
  'mkfs'
  'dd[[:space:]]+if='
)

guardiao() {
  local arq="$1" p
  for p in "${GUARDAS[@]}"; do
    if grep -Eq -- "$p" "$arq"; then printf '%s\n' "$p"; return 1; fi
  done
  return 0
}

atualizar_status() {
  local tmp; tmp="$(mktemp)"
  jq --arg s "$2" '.status = $s' "$1" > "$tmp" && mv "$tmp" "$1"
}

cmd_init() {
  local d
  for d in fila aprovacoes resultados scripts sandbox logs; do
    mkdir -p "$RAIZ/$d"
    [[ -f "$RAIZ/$d/.gitkeep" ]] || touch "$RAIZ/$d/.gitkeep"
  done
  local gi="$RAIZ/.gitignore"
  touch "$gi"
  if ! grep -q '^sandbox/\*' "$gi" 2>/dev/null; then
    echo '# maquinario - execucao descartavel e logs' >> "$gi"
    echo 'sandbox/*' >> "$gi"
    echo '!sandbox/.gitkeep' >> "$gi"
    echo 'logs/*' >> "$gi"
    echo '!logs/.gitkeep' >> "$gi"
  fi
  echo "maquinario: estrutura de estado criada em $RAIZ"
}

cmd_registrar() {
  local origem="${1:-}" descricao="${2:-}"
  [[ -n "$origem" && -n "$descricao" ]] || erro 'uso: maquinario.sh registrar <arquivo.sh> "<descricao>"'
  [[ -f "$origem" ]] || erro "arquivo nao encontrado: $origem"

  local base id destino sha
  base="$(basename "$origem" .sh | tr ' ' '-' | tr -cd 'A-Za-z0-9_-')"
  id="$(date +%Y%m%d-%H%M%S)-${base:-script}"
  destino="$SCRIPTS/$id.sh"

  cp "$origem" "$destino"
  sha="$(sha_de "$destino")"

  jq -n --arg id "$id" --arg descricao "$descricao" --arg script "scripts/$id.sh" \
        --arg sha "$sha" --arg agora "$(agora)" --arg autor "${USER:-local}" \
        '{id:$id, descricao:$descricao, script:$script, sha256:$sha, criado_em:$agora, autor:$autor, status:"pendente"}' \
        > "$FILA/$id.json"

  echo "pedido criado: $id"
  echo "revise com: ./conector/maquinario.sh ver $id"
}

cmd_listar() {
  local f id st desc achou=0
  printf '%-32s %-12s %s\n' ID STATUS DESCRICAO
  for f in "$FILA"/*.json; do
    achou=1
    id="$(jq -r .id "$f")"; st="$(jq -r .status "$f")"; desc="$(jq -r .descricao "$f")"
    printf '%-32s %-12s %s\n' "$id" "$st" "$desc"
  done
  if (( achou == 0 )); then echo "(fila vazia)"; fi
}

cmd_ver() {
  local id="${1:-}"
  [[ -n "$id" ]] || erro "uso: maquinario.sh ver <id>"
  local f="$FILA/$id.json"
  [[ -f "$f" ]] || erro "pedido nao encontrado: $id"
  echo "== metadados =="; jq . "$f"
  echo "== script =="; cat "$SCRIPTS/$id.sh"
  echo "== sha256 agora =="; sha_de "$SCRIPTS/$id.sh"
}

cmd_aprovar() {
  local id="${1:-}"
  [[ -n "$id" ]] || erro "uso: maquinario.sh aprovar <id>"
  local f="$FILA/$id.json"
  [[ -f "$f" ]] || erro "pedido nao encontrado: $id"
  [[ "$(jq -r .status "$f")" == "pendente" ]] || erro "nao da pra aprovar: status atual $(jq -r .status "$f")"

  local sha; sha="$(sha_de "$SCRIPTS/$id.sh")"
  [[ "$sha" == "$(jq -r .sha256 "$f")" ]] || erro "o script mudou depois do registro — registre de novo"

  jq -n --arg id "$id" --arg sha "$sha" --arg agora "$(agora)" --arg quem "${USER:-local}" \
    '{id:$id, sha256:$sha, decisao:"aprovado", decidido_em:$agora, aprovador:("cli:"+$quem)}' \
    > "$APROVACOES/$id.json"
  echo "aprovado: $id"
}

cmd_rejeitar() {
  local id="${1:-}" motivo="${2:-sem motivo}"
  [[ -n "$id" ]] || erro "uso: maquinario.sh rejeitar <id> [motivo]"
  local f="$FILA/$id.json"
  [[ -f "$f" ]] || erro "pedido nao encontrado: $id"
  local sha; sha="$(sha_de "$SCRIPTS/$id.sh")"
  jq -n --arg id "$id" --arg sha "$sha" --arg agora "$(agora)" --arg quem "${USER:-local}" --arg motivo "$motivo" \
    '{id:$id, sha256:$sha, decisao:"rejeitado", decidido_em:$agora, aprovador:("cli:"+$quem), motivo:$motivo}' \
    > "$APROVACOES/$id.json"
  echo "rejeitado: $id"
}

cmd_status() {
  local f st; local -A cont=()
  for f in "$FILA"/*.json; do
    st="$(jq -r .status "$f")"
    cont["$st"]=$(( ${cont["$st"]:-0} + 1 ))
  done
  if (( ${#cont[@]} == 0 )); then echo "(fila vazia)"; return; fi
  for st in "${!cont[@]}"; do printf '%-12s %s\n' "$st" "${cont[$st]}"; done
}

executar_um() {
  local id="$1" fjson="$2" script="$3"
  local workdir="$SANDBOX/$id" log="$LOGS/$id.log"
  local inicio_ms fim_ms dur rc=0

  atualizar_status "$fjson" "executando"
  rm -rf "$workdir"; mkdir -p "$workdir" "$LOGS" "$RESULTADOS"

  inicio_ms="$(date +%s%3N)"
  {
    echo "== maquinario: $id"
    echo "== inicio: $(agora)"
    echo "== script: scripts/$id.sh"
    echo "== sha256: $(sha_de "$script")"
    echo
  } > "$log"

  set +e
  ( cd "$workdir" && timeout --kill-after=10 "$TIMEOUT_SEG" bash -euo pipefail "$script" ) >> "$log" 2>&1
  rc=$?
  set -e

  fim_ms="$(date +%s%3N)"; dur=$(( fim_ms - inicio_ms ))
  { echo; echo "== fim: $(agora)"; echo "== codigo_saida: $rc"; echo "== duracao_ms: $dur"; } >> "$log"

  jq -n --arg id "$id" --argjson rc "$rc" --argjson dur "$dur" \
        --arg inicio "$(date -d "@$(( inicio_ms / 1000 ))" '+%Y-%m-%dT%H:%M:%S%z')" --arg fim "$(agora)" \
        --arg log "logs/$id.log" --arg saida "$(tail -c 2000 "$log")" \
        '{id:$id, codigo_saida:$rc, duracao_ms:$dur, inicio:$inicio, fim:$fim, log:$log, saida:$saida}' \
        > "$RESULTADOS/$id.json"

  if [[ $rc -eq 0 ]]; then atualizar_status "$fjson" "concluido"; else atualizar_status "$fjson" "falhou"; fi
  echo "executado: $id (rc=$rc, ${dur}ms) — log: logs/$id.log"
}

cmd_executar() {
  local f id st ap decisao sha_fila sha_ap sha_atual script motivo
  git -C "$RAIZ" pull --ff-only --quiet >/dev/null 2>&1 || true
  for f in "$FILA"/*.json; do
    id="$(basename "$f" .json)"
    st="$(jq -r .status "$f")"
    [[ "$st" == "pendente" ]] || continue

    ap="$APROVACOES/$id.json"
    [[ -f "$ap" ]] || continue
    decisao="$(jq -r '.decisao // ""' "$ap")"

    if [[ "$decisao" == "rejeitado" ]]; then
      atualizar_status "$f" "rejeitado"; echo "rejeitado: $id"; continue
    fi
    [[ "$decisao" == "aprovado" ]] || continue

    sha_fila="$(jq -r .sha256 "$f")"
    sha_ap="$(jq -r .sha256 "$ap")"
    script="$RAIZ/$(jq -r .script "$f")"
    sha_atual="$(sha_de "$script")"

    if [[ "$sha_atual" != "$sha_fila" || "$sha_fila" != "$sha_ap" ]]; then
      atualizar_status "$f" "bloqueado"
      echo "BLOQUEADO: $id — hash divergente (a aprovacao nao vale mais)"
      continue
    fi

    if ! motivo="$(guardiao "$script")"; then
      atualizar_status "$f" "bloqueado"
      echo "BLOQUEADO: $id — padrao proibido: $motivo"
      continue
    fi

    executar_um "$id" "$f" "$script"
  done
}

case "${1:-}" in
  init)      cmd_init ;;
  registrar) cmd_registrar "${2:-}" "${3:-}" ;;
  listar)    cmd_listar ;;
  ver)       cmd_ver "${2:-}" ;;
  aprovar)   cmd_aprovar "${2:-}" ;;
  rejeitar)  cmd_rejeitar "${2:-}" "${3:-}" ;;
  executar)  cmd_executar ;;
  status)    cmd_status ;;
  *)         uso; exit 1 ;;
esac
