param([switch]$Destacado)

$ErrorActionPreference = 'Continue'

# Este arquivo vive num caminho SEM ACENTO de proposito. O caminho do projeto tem "Entregaveis"
# com acento, e o console desta maquina roda em codepage 850: um comando colado com o acento
# pode nao resolver, e o PowerShell sai SEM GRAVAR NADA, o que parece "rodei e nao aconteceu".
# Por isso tambem o log comeca antes de qualquer descoberta de diretorio.

$bootLog = Join-Path $env:USERPROFILE '.fiapx-b1.log'
$pidFile = Join-Path $env:USERPROFILE '.fiapx-b1.pid'

function Write-Boot([string]$m) {
  "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m | Add-Content -LiteralPath $bootLog -Encoding utf8
}

function Get-FreeMb {
  $o = Get-CimInstance Win32_OperatingSystem
  [math]::Round($o.FreePhysicalMemory / 1024)
}

function Get-CodeCount {
  @(Get-Process Code -ErrorAction SilentlyContinue).Count
}

# O sinal de "o editor fechou" e JANELA, nao processo. Medido 2026-12-05: com todas as janelas
# fechadas sobra 1 Code.exe sem --type= que nunca morre, entao esperar a contagem chegar a zero
# espera para sempre - foi o que travou duas rodadas em "aguardando o VS Code fechar".
function Get-CodeWindows {
  @(Get-Process Code -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 }).Count
}

# Fechar a janela de um console manda CTRL_CLOSE_EVENT para todo processo preso a ele, e o
# launcher morria junto - medido 2026-12-05, duas vezes. Destacado ele ganha console proprio.
if (-not $Destacado) {
  if (Test-Path -LiteralPath $pidFile) {
    $antigo = Get-Content -LiteralPath $pidFile -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($antigo -and (Get-Process -Id $antigo -ErrorAction SilentlyContinue)) {
      Write-Host ""
      Write-Host "  Ja existe um launcher rodando (pid $antigo). Nao vou subir um segundo."
      Write-Host "  Acompanhar:  type %USERPROFILE%\.fiapx-b1.log"
      Write-Host "  Cancelar:    taskkill /PID $antigo /F"
      Write-Host ""
      exit 0
    }
  }
  Write-Boot "---- relancando destacado ----"
  $p = Start-Process -FilePath "powershell.exe" -PassThru -WindowStyle Hidden -ArgumentList @(
    "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $PSCommandPath, "-Destacado"
  )
  Set-Content -LiteralPath $pidFile -Value $p.Id -Encoding ascii
  Write-Host ""
  Write-Host "  Launcher destacado: pid $($p.Id)."
  Write-Host "  ESTA JANELA PODE SER FECHADA - ele nao morre mais junto."
  Write-Host ""
  Write-Host "  Agora feche TODAS as janelas do VS Code. Ele espera ate 40 min, da 30 s"
  Write-Host "  para a memoria assentar e sobe o cluster sozinho."
  Write-Host ""
  Write-Host "  Acompanhar:   type %USERPROFILE%\.fiapx-b1.log"
  Write-Host "  Cancelar:     taskkill /PID $($p.Id) /F"
  Write-Host ""
  exit 0
}

Write-Boot "================ launcher destacado iniciado (pid $PID) ================"

$base = Join-Path $env:USERPROFILE 'PROJETOS\FIAP'
if (-not (Test-Path -LiteralPath $base)) {
  Write-Boot "ABORTOU: nao existe $base"
  Remove-Item -LiteralPath $pidFile -ErrorAction SilentlyContinue
  exit 2
}

$dir = Get-ChildItem -LiteralPath $base -Directory |
       Where-Object { $_.Name -like 'Entreg*Hackaton' } |
       Select-Object -First 1

if ($null -eq $dir) {
  Write-Boot "ABORTOU: nenhum diretorio 'Entreg*Hackaton' em $base"
  Remove-Item -LiteralPath $pidFile -ErrorAction SilentlyContinue
  exit 2
}

$scripts = Join-Path $dir.FullName 'fiapx-infra\scripts'
$runner = Join-Path $scripts 'b1-cluster-run.sh'
$bash = 'C:\Program Files\Git\bin\bash.exe'

foreach ($alvo in @($scripts, $runner, $bash)) {
  if (-not (Test-Path -LiteralPath $alvo)) {
    Write-Boot "ABORTOU: nao encontrei $alvo"
    Remove-Item -LiteralPath $pidFile -ErrorAction SilentlyContinue
    exit 3
  }
}

Write-Boot ("projeto: {0}" -f $dir.FullName)
Write-Boot ("fisica livre: {0} MB; janelas Code: {1} (em {2} processos)" -f (Get-FreeMb), (Get-CodeWindows), (Get-CodeCount))
Write-Boot "aguardando as janelas do VS Code fecharem (limite 40 min)"

# Batimento a cada 60 s: sem ele nao da para distinguir "esperando" de "morto", e foi essa
# duvida que levou a fechar a janela do console e matar a rodada.
$esperou = 0
while ($esperou -lt 2400) {
  if ((Get-CodeWindows) -eq 0) { break }
  Start-Sleep -Seconds 5
  $esperou += 5
  if (($esperou % 60) -eq 0) {
    Write-Boot ("  ...vivo, esperando ha {0}s; {1} janelas Code em {2} processos; {3} MB livres" -f $esperou, (Get-CodeWindows), (Get-CodeCount), (Get-FreeMb))
  }
}

if ((Get-CodeWindows) -ne 0) {
  Write-Boot "ABORTOU: VS Code ainda aberto depois de 40 min; o cluster NAO subiu"
  Remove-Item -LiteralPath $pidFile -ErrorAction SilentlyContinue
  exit 1
}

Write-Boot ("janelas do VS Code fecharam apos {0}s; 30s para a memoria assentar" -f $esperou)
Start-Sleep -Seconds 30
Write-Boot ("fisica livre com o editor fechado: {0} MB; sobraram {1} processos Code sem janela" -f (Get-FreeMb), (Get-CodeCount))
Write-Boot "chamando b1-cluster-run.sh"

# Caminho RELATIVO de proposito: o bash recebe um argumento sem acento e sem espaco, e herda
# o diretorio corrente ja resolvido pelo PowerShell.
Set-Location -LiteralPath $scripts
& $bash './b1-cluster-run.sh'

Write-Boot ("b1-cluster-run.sh terminou com codigo {0}" -f $LASTEXITCODE)
Write-Boot ("fisica livre ao fim: {0} MB" -f (Get-FreeMb))
Write-Boot "log detalhado da rodada esta na raiz do projeto, em .b1-cluster-run-<data>-<hora>.log"
Remove-Item -LiteralPath $pidFile -ErrorAction SilentlyContinue
