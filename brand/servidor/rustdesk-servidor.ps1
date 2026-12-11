<#
  Servidor do Suporte remoto (RustDesk hbbs/hbbr no Windows Server).

  Uso (PowerShell como administrador, na pasta onde estão hbbs.exe e hbbr.exe):
    .\rustdesk-servidor.ps1 -Status       mostra se está tudo de pé (processos, portas, chave)
    .\rustdesk-servidor.ps1 -Instalar     libera o firewall do Windows e cria as tarefas:
                                          - inicia o hbbs/hbbr ao ligar o servidor (sem ninguém logado)
                                          - vigia a cada 2 min e reinicia o que cair
                                          - reinício preventivo todo dia às 04:30
    .\rustdesk-servidor.ps1 -Vigiar       (usado pela tarefa) confere e reinicia se precisar
    .\rustdesk-servidor.ps1 -Reiniciar    reinicia os dois agora
    .\rustdesk-servidor.ps1 -Remover      apaga as tarefas (não mexe no firewall nem na chave)

  Importante: o hbbs lê a chave (id_ed25519) da PASTA EM QUE É INICIADO. Iniciado de outra pasta,
  ele cria uma chave nova e todos os clientes param de conectar. Este script sempre inicia na pasta certa.
#>
param(
  [switch]$Instalar, [switch]$Vigiar, [switch]$Status, [switch]$Reiniciar, [switch]$Remover,
  [string]$Pasta = "",
  [string]$Relay = "suporte.marketingcerto.com"
)
$ErrorActionPreference = "Stop"

function Find-Folder {
  if ($Pasta -and (Test-Path (Join-Path $Pasta "hbbs.exe"))) { return (Resolve-Path $Pasta).Path }
  if (Test-Path (Join-Path $PSScriptRoot "hbbs.exe")) { return $PSScriptRoot }
  $p = Get-Process hbbs -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($p -and $p.Path) { return (Split-Path $p.Path) }
  foreach ($c in @("C:\rustdesk-server", "C:\RustDesk-Server", "C:\rustdesk", "C:\RustDesk", "C:\Program Files\RustDesk Server")) {
    if (Test-Path (Join-Path $c "hbbs.exe")) { return $c }
  }
  throw "Não achei o hbbs.exe. Rode de novo com -Pasta 'C:\caminho\da\pasta'."
}

$Dir = Find-Folder
$Log = Join-Path $Dir "vigia.log"
function Write-Log($m) {
  $line = (Get-Date -Format "yyyy-MM-dd HH:mm:ss") + "  " + $m
  Add-Content -Path $Log -Value $line -Encoding UTF8
  Write-Host $line
  # Guarda só as últimas 2000 linhas.
  if ((Get-Item $Log).Length -gt 400KB) { (Get-Content $Log -Tail 2000) | Set-Content $Log -Encoding UTF8 }
}

function Test-Tcp($port) { [bool](Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue) }
function Test-Udp($port) { [bool](Get-NetUDPEndpoint -LocalPort $port -ErrorAction SilentlyContinue) }

function Get-Health {
  [pscustomobject]@{
    hbbs      = [bool](Get-Process hbbs -ErrorAction SilentlyContinue)
    hbbr      = [bool](Get-Process hbbr -ErrorAction SilentlyContinue)
    tcp21115  = Test-Tcp 21115
    tcp21116  = Test-Tcp 21116
    udp21116  = Test-Udp 21116
    tcp21117  = Test-Tcp 21117
  }
}

function Stop-All {
  Get-Process hbbs, hbbr -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 2
}

function Start-All {
  if (-not (Get-Process hbbr -ErrorAction SilentlyContinue)) {
    Start-Process -FilePath (Join-Path $Dir "hbbr.exe") -WorkingDirectory $Dir -WindowStyle Hidden
  }
  if (-not (Get-Process hbbs -ErrorAction SilentlyContinue)) {
    Start-Process -FilePath (Join-Path $Dir "hbbs.exe") -ArgumentList @("-r", "$($Relay):21117") -WorkingDirectory $Dir -WindowStyle Hidden
  }
  Start-Sleep -Seconds 5
}

function Show-Key {
  $pub = Join-Path $Dir "id_ed25519.pub"
  if (Test-Path $pub) { "Chave pública: " + (Get-Content $pub -Raw).Trim() } else { "ATENÇÃO: não há id_ed25519.pub em $Dir" }
}

if ($Status) {
  Write-Host "Pasta: $Dir"
  Get-Health | Format-List
  Write-Host (Show-Key)
  Write-Host "Esperado nos programas: bTL39rYtgkj9c2kJeBhdpr6LK2iDPSqGPM8SVAzES9Y="
  Get-ScheduledTask -TaskName "RustDesk Servidor*" -ErrorAction SilentlyContinue | Format-Table TaskName, State
  if (Test-Path $Log) { Write-Host "`nÚltimas linhas do vigia:"; Get-Content $Log -Tail 10 }
  exit 0
}

if ($Reiniciar) { Write-Log "Reinício pedido"; Stop-All; Start-All; Get-Health | Format-List; exit 0 }

if ($Vigiar) {
  $h = Get-Health
  $ok = $h.hbbs -and $h.hbbr -and $h.tcp21116 -and $h.udp21116 -and $h.tcp21117
  if (-not $ok) {
    Write-Log ("Problema: " + ($h | ConvertTo-Json -Compress) + " — reiniciando")
    Stop-All; Start-All
    $h2 = Get-Health
    Write-Log ("Depois do reinício: " + ($h2 | ConvertTo-Json -Compress))
  }
  exit 0
}

if ($Remover) {
  "RustDesk Servidor - Iniciar", "RustDesk Servidor - Vigia", "RustDesk Servidor - Reinicio diario" | ForEach-Object {
    Unregister-ScheduledTask -TaskName $_ -Confirm:$false -ErrorAction SilentlyContinue
  }
  Write-Host "Tarefas removidas."
  exit 0
}

if ($Instalar) {
  # 1) Firewall do Windows
  Get-NetFirewallRule -DisplayName "RustDesk Servidor*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
  New-NetFirewallRule -DisplayName "RustDesk Servidor TCP" -Direction Inbound -Protocol TCP -LocalPort 21115-21119 -Action Allow | Out-Null
  New-NetFirewallRule -DisplayName "RustDesk Servidor UDP" -Direction Inbound -Protocol UDP -LocalPort 21116 -Action Allow | Out-Null
  Write-Host "Firewall do Windows liberado (TCP 21115-21119, UDP 21116)."

  # 2) Tarefas (rodam como SYSTEM, sem precisar de ninguém logado)
  $script = $PSCommandPath
  $base = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`" -Pasta `"$Dir`" -Relay `"$Relay`""
  $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
  $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
         -ExecutionTimeLimit (New-TimeSpan -Minutes 5) -MultipleInstances IgnoreNew

  $a1 = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "$base -Vigiar"
  $t1 = New-ScheduledTaskTrigger -AtStartup
  $t1.Delay = "PT30S"
  Register-ScheduledTask -TaskName "RustDesk Servidor - Iniciar" -Action $a1 -Trigger $t1 -Principal $principal -Settings $set -Force | Out-Null

  $t2 = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)
  Register-ScheduledTask -TaskName "RustDesk Servidor - Vigia" -Action $a1 -Trigger $t2 -Principal $principal -Settings $set -Force | Out-Null

  $a3 = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "$base -Reiniciar"
  $t3 = New-ScheduledTaskTrigger -Daily -At "04:30"
  Register-ScheduledTask -TaskName "RustDesk Servidor - Reinicio diario" -Action $a3 -Trigger $t3 -Principal $principal -Settings $set -Force | Out-Null
  Write-Host "Tarefas criadas: iniciar ao ligar, vigia a cada 2 min e reinício diário às 04:30."

  # 3) Passa a rodar pelo vigia (escondido, na pasta certa). Feche as janelas pretas antigas do hbbs/hbbr.
  Write-Log "Instalado. Reiniciando hbbs/hbbr pela pasta $Dir"
  Stop-All; Start-All
  Get-Health | Format-List
  Write-Host (Show-Key)
  exit 0
}

Write-Host "Use -Status, -Instalar, -Vigiar, -Reiniciar ou -Remover."
