# Fluxo de aprovação — Maquinário Binário

## Estados (campo `status` de `fila/<id>.json`)

    pendente ──(aprovacoes/<id>.json → aprovado)──> executando ──> concluido | falhou
       │
       ├──(aprovacoes/<id>.json → rejeitado)──────> rejeitado
       └──(sha256 divergente / guardião)──────────> bloqueado

## Quem escreve o quê

| arquivo | quem escreve | quando |
|---|---|---|
| `scripts/<id>.ps1` | conector `registrar` | entrada do script |
| `fila/<id>.json` | registrar (cria) / executor (status) | início e fim da execução |
| `aprovacoes/<id>.json` | aprovador web/celular ou conector `aprovar` | decisão humana |
| `resultados/<id>.json` | executor | fim da execução |
| `logs/<id>.log` | executor | durante a execução (gitignored) |
| `sandbox/<id>/` | executor | durante a execução (gitignored) |

## Invariantes

1. Sem `aprovacoes/<id>.json` com decisao "aprovado", o executor não executa nada.
2. A aprovação carrega o sha256 do texto exibido; o executor recalcula. Se divergir → bloqueado.
3. O sha256 é calculado sobre o texto com fim de linha normalizado (LF). CRLF do Windows não muda o hash.
4. Execução: cwd em `sandbox/<id>/`, timeout 120 s (`MAQUINARIO_TIMEOUT`), script executado pelo host (PowerShell no Windows; bash no Codespace).
5. Guardião bloqueia `sudo`, `rm -rf /`, `curl`/`wget` canalizados pra shell, `mkfs`, `dd if=`.
6. Segredo só em GitHub Secrets / Codespace Secrets — nunca em arquivo lido pela IA.
