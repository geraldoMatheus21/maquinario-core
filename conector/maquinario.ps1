#requires -Version 5.1
<#
maquinario.ps1 — conector CLI do Maquinário Binário (PowerShell)
Uso: .\conector\maquinario.ps1 <comando> [args]
#>

$ErrorActionPreference = 'Stop'

$Raiz = $env:MAQUINARIO_RAIZ
if (-not $Raiz) { try { $Raiz = (git -C $PSScriptRoot rev-parse --show-superproject-working-tree 2>$null).Trim() } catch { $Raiz = $null } }
if (-not $Raiz) { $Raiz = Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }
$Fila       = Join-Path $Raiz 'fila'
$Aprovacoes = Join-Path $Raiz 'aprovacoes'
$Resultados = Join-Path $Raiz 'resultados'
$Scripts    = Join-Path $Raiz 'scripts'
$Sandbox    = Join-Path $Raiz 'sandbox'
$Logs       = Join-Path $Raiz 'logs'
$TimeoutSeg = if ($env:MAQUINARIO_TIMEOUT) { [int]$env:MAQUINARIO_TIMEOUT } else { 120 }
$Autor      = if ($env:USERNAME) { $env:USERNAME } else { 'local' }
$Utf8SemBom = New-Object System.Text.UTF8Encoding($false)

foreach ($d in @($Fila, $Aprovacoes, $Resultados, $Scripts, $Sandbox, $Logs)) {
  if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d | Out-Null }
}

function Erro([string]$msg) { Write-Host "erro: $msg" -ForegroundColor Red; exit 1 }
function Agora { (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz') }
function Sha-De([string]$caminho) {
  $texto = [System.IO.File]::ReadAllText($caminho)
  $norm = $texto -replace "`r`n", "`n"
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($norm)
  $h = [System.Security.Cryptography.SHA256]::Create().ComputeHash($bytes)
  ($h | ForEach-Object { $_.ToString('x2') }) -join ''
}
function Caminho-Do-Script($meta) { Join-Path $Raiz ($meta.script -replace '/', '\') }

function Ler-Json([string]$caminho) {
  ConvertFrom-Json (Get-Content -LiteralPath $caminho -Raw -Encoding UTF8)
}
function Salvar-Json([string]$caminho, $obj) {
  $json = $obj | ConvertTo-Json -Depth 10
  [System.IO.File]::WriteAllText($caminho, $json + "`n", $Utf8SemBom)
}
function Atualizar-Status([string]$filaJson, [string]$novo) {
  $o = Ler-Json $filaJson
  $o.status = $novo
  Salvar-Json $filaJson $o
}

function Uso {
  @(
    'Uso: .\conector\maquinario.ps1 <comando>',
    '',
    '  registrar <arquivo.ps1> "<descricao>"   cria um pedido de aprovacao',
    '  listar                                   mostra a fila',
    '  ver <id>                                 mostra o script e o sha256',
    '  aprovar <id>                             aprova pelo terminal (uso local)',
    '  rejeitar <id> [motivo]                   rejeita',
    '  executar                                 executa os pedidos aprovados',
    '  status                                   resumo por status'
  ) | ForEach-Object { Write-Host $_ }
}

$Guardas = @(
  'sudo',
  'rm\s+-[A-Za-z]*r[A-Za-z]*f?[A-Za-z]*\s+/',
  '(curl|wget)[^|]*\|\s*(ba|z)?sh',
  'mkfs',
  'dd\s+if='
)

function Guardiao([string]$arquivo) {
  $texto = Get-Content -LiteralPath $arquivo -Raw -Encoding UTF8
  foreach ($p in $Guardas) { if ($texto -match $p) { return $p } }
  return $null
}

function Cmd-Init {
  foreach ($d in 'fila','aprovacoes','resultados','scripts','sandbox','logs') {
    $p = Join-Path $Raiz $d
    New-Item -ItemType Directory -Path $p -Force | Out-Null
    $gk = Join-Path $p '.gitkeep'
    if (-not (Test-Path $gk)) { New-Item -ItemType File -Path $gk | Out-Null }
  }
  $gi = Join-Path $Raiz '.gitignore'
  $c = if (Test-Path $gi) { Get-Content -LiteralPath $gi -Raw } else { '' }
  if ($c -notmatch 'sandbox/\*') { Add-Content -LiteralPath $gi -Value "`n# maquinario - execucao descartavel e logs`nsandbox/*`n!sandbox/.gitkeep`nlogs/*`n!logs/.gitkeep" }
  Write-Host "maquinario: estrutura de estado criada em $Raiz"
}

function Cmd-Registrar([string]$origem, [string]$descricao) {
  if (-not $origem -or -not $descricao) { Erro 'uso: maquinario.ps1 registrar <arquivo.ps1> "<descricao>"' }
  if (-not (Test-Path -LiteralPath $origem)) { Erro "arquivo nao encontrado: $origem" }

  $ext  = [System.IO.Path]::GetExtension($origem)
  $base = [System.IO.Path]::GetFileNameWithoutExtension($origem)
  $base = ($base -replace '\s+', '-') -replace '[^A-Za-z0-9_-]', ''
  if (-not $base) { $base = 'script' }
  $id   = "$(Get-Date -Format 'yyyyMMdd-HHmmss')-$base"
  $nome = "$id$ext"
  $destino = Join-Path $Scripts $nome

  Copy-Item -LiteralPath $origem -Destination $destino -Force
  $sha = Sha-De $destino

  $meta = [ordered]@{
    id        = $id
    descricao = $descricao
    script    = "scripts/$nome"
    sha256    = $sha
    criado_em = (Agora)
    autor     = $Autor
    status    = 'pendente'
  }
  Salvar-Json (Join-Path $Fila "$id.json") $meta

  Write-Host "pedido criado: $id"
  Write-Host "revise com: .\conector\maquinario.ps1 ver $id"
}

function Cmd-Listar {
  $arquivos = @(Get-ChildItem -LiteralPath $Fila -Filter *.json -ErrorAction SilentlyContinue)
  if ($arquivos.Count -eq 0) { Write-Host '(fila vazia)'; return }
  '{0,-32} {1,-12} {2}' -f 'ID','STATUS','DESCRICAO' | Write-Host
  foreach ($a in $arquivos) {
    $o = Ler-Json $a.FullName
    '{0,-32} {1,-12} {2}' -f $o.id, $o.status, $o.descricao | Write-Host
  }
}

function Cmd-Ver([string]$id) {
  if (-not $id) { Erro 'uso: maquinario.ps1 ver <id>' }
  $f = Join-Path $Fila "$id.json"
  if (-not (Test-Path -LiteralPath $f)) { Erro "pedido nao encontrado: $id" }
  Write-Host '== metadados =='
  Write-Host (Get-Content -LiteralPath $f -Raw -Encoding UTF8)
  Write-Host '== script =='
  $sp = Caminho-Do-Script (Ler-Json $f)
  Write-Host (Get-Content -LiteralPath $sp -Raw -Encoding UTF8)
  Write-Host '== sha256 agora =='
  Write-Host (Sha-De $sp)
}

function Cmd-Aprovar([string]$id) {
  if (-not $id) { Erro 'uso: maquinario.ps1 aprovar <id>' }
  $f = Join-Path $Fila "$id.json"
  if (-not (Test-Path -LiteralPath $f)) { Erro "pedido nao encontrado: $id" }
  $meta = Ler-Json $f
  if ($meta.status -ne 'pendente') { Erro "nao da pra aprovar: status atual $($meta.status)" }

  $sp  = Caminho-Do-Script $meta
  $sha = Sha-De $sp
  if ($sha -ne $meta.sha256) { Erro 'o script mudou depois do registro — registre de novo' }

  $reg = [ordered]@{
    id          = $id
    sha256      = $sha
    decisao     = 'aprovado'
    decidido_em = (Agora)
    aprovador   = "cli:$Autor"
  }
  Salvar-Json (Join-Path $Aprovacoes "$id.json") $reg
  Write-Host "aprovado: $id"
}

function Cmd-Rejeitar([string]$id, [string]$motivo = 'sem motivo') {
  if (-not $id) { Erro 'uso: maquinario.ps1 rejeitar <id> [motivo]' }
  $f = Join-Path $Fila "$id.json"
  if (-not (Test-Path -LiteralPath $f)) { Erro "pedido nao encontrado: $id" }
  $sha = Sha-De (Caminho-Do-Script (Ler-Json $f))

  $reg = [ordered]@{
    id          = $id
    sha256      = $sha
    decisao     = 'rejeitado'
    decidido_em = (Agora)
    aprovador   = "cli:$Autor"
    motivo      = $motivo
  }
  Salvar-Json (Join-Path $Aprovacoes "$id.json") $reg
  Write-Host "rejeitado: $id"
}

function Cmd-Status {
  $arquivos = @(Get-ChildItem -LiteralPath $Fila -Filter *.json -ErrorAction SilentlyContinue)
  if ($arquivos.Count -eq 0) { Write-Host '(fila vazia)'; return }
  $arquivos | ForEach-Object { (Ler-Json $_.FullName).status } | Group-Object |
    ForEach-Object { '{0,-12} {1}' -f $_.Name, $_.Count | Write-Host }
}

function Executar-Um([string]$id, [string]$filaJson, [string]$scriptPath) {
  Atualizar-Status $filaJson 'executando'

  $workdir = Join-Path $Sandbox $id
  if (Test-Path -LiteralPath $workdir) { Remove-Item -LiteralPath $workdir -Recurse -Force }
  New-Item -ItemType Directory -Path $workdir -Force | Out-Null

  $log = Join-Path $Logs "$id.log"
  $inicio = Get-Date
  $cab = @("== maquinario: $id", "== inicio: $(Agora)", "== script: $(Split-Path -Leaf $scriptPath)", "== sha256: $(Sha-De $scriptPath)", '')
  [System.IO.File]::WriteAllText($log, ($cab -join "`n") + "`n", $Utf8SemBom)

  $exe = (Get-Process -Id $PID).Path
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $exe
  $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`""
  $psi.WorkingDirectory = $workdir
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.CreateNoWindow = $true

  $p = [System.Diagnostics.Process]::Start($psi)
  $tOut = $p.StandardOutput.ReadToEndAsync()
  $tErr = $p.StandardError.ReadToEndAsync()

  if (-not $p.WaitForExit($TimeoutSeg * 1000)) {
    try { $p.Kill() } catch {}
    $rc = 124
  } else {
    $rc = $p.ExitCode
  }

  $saida = $tOut.Result + $tErr.Result
  if ($saida) { [System.IO.File]::AppendAllText($log, $saida, $Utf8SemBom) }

  $fim = Get-Date
  $dur = [int]($fim - $inicio).TotalMilliseconds
  [System.IO.File]::AppendAllText($log, "`n== fim: $(Agora)`n== codigo_saida: $rc`n== duracao_ms: $dur`n", $Utf8SemBom)

  $res = [ordered]@{
    id           = $id
    codigo_saida = $rc
    duracao_ms   = $dur
    inicio       = $inicio.ToString('yyyy-MM-ddTHH:mm:sszzz')
    fim          = $fim.ToString('yyyy-MM-ddTHH:mm:sszzz')
    log          = "logs/$id.log"
  }
  Salvar-Json (Join-Path $Resultados "$id.json") $res

  if ($rc -eq 0) { Atualizar-Status $filaJson 'concluido' } else { Atualizar-Status $filaJson 'falhou' }
  Write-Host "executado: $id (rc=$rc, ${dur}ms) — log: logs/$id.log"
}

function Cmd-Executar {
  $arquivos = @(Get-ChildItem -LiteralPath $Fila -Filter *.json -ErrorAction SilentlyContinue)
  try { git -C $Raiz pull --ff-only --quiet 2>$null | Out-Null } catch {}
  foreach ($a in $arquivos) {
    $id = [System.IO.Path]::GetFileNameWithoutExtension($a.Name)
    $meta = Ler-Json $a.FullName
    if ($meta.status -ne 'pendente') { continue }

    $apPath = Join-Path $Aprovacoes "$id.json"
    if (-not (Test-Path -LiteralPath $apPath)) { continue }
    $ap = Ler-Json $apPath

    if ($ap.decisao -eq 'rejeitado') {
      Atualizar-Status $a.FullName 'rejeitado'
      Write-Host "rejeitado: $id"
      continue
    }
    if ($ap.decisao -ne 'aprovado') { continue }

    $scriptPath = Caminho-Do-Script $meta
    $shaAtual = Sha-De $scriptPath

    if ($shaAtual -ne $meta.sha256 -or $meta.sha256 -ne $ap.sha256) {
      Atualizar-Status $a.FullName 'bloqueado'
      Write-Host "BLOQUEADO: $id — hash divergente (a aprovacao nao vale mais)"
      continue
    }

    $motivo = Guardiao $scriptPath
    if ($motivo) {
      Atualizar-Status $a.FullName 'bloqueado'
      Write-Host "BLOQUEADO: $id — padrao proibido: $motivo"
      continue
    }

    Executar-Um $id $a.FullName $scriptPath
  }
}

$cmd = if ($args.Count -gt 0) { $args[0] } else { '' }
switch ($cmd) {
  'init'      { Cmd-Init }
  'registrar' { Cmd-Registrar $args[1] $args[2] }
  'listar'    { Cmd-Listar }
  'ver'       { Cmd-Ver $args[1] }
  'aprovar'   { Cmd-Aprovar $args[1] }
  'rejeitar'  { if ($args.Count -gt 2) { Cmd-Rejeitar $args[1] $args[2] } else { Cmd-Rejeitar $args[1] } }
  'executar'  { Cmd-Executar }
  'status'    { Cmd-Status }
  default     { Uso }
}

