<#
  Vigia geral do servidor (SQL Server, IIS, online/pm2, memoria).
  Uso (PowerShell como administrador):
    .\vigia-servidor.ps1 -Status     mostra memoria, servicos e testes (nao muda nada)
    .\vigia-servidor.ps1 -Instalar   cria a tarefa que roda o vigia a cada 2 min (como SYSTEM)
    .\vigia-servidor.ps1 -Vigiar     (usado pela tarefa) confere e corrige
    .\vigia-servidor.ps1 -Remover    apaga a tarefa
  O que o vigia faz a cada 2 minutos:
    - fecha Chrome "orfao" (sobrou de um programa que caiu) e Chrome que passou de 3 GB (vazamento)
    - memoria quase no fim (2 conferencias seguidas): reinicia o mc-online e o bs-online (contas voltam sem QR)
    - SQL Server parado: liga. SQL sem responder 3 vezes seguidas: reinicia o servico
    - IIS (W3SVC/WAS) parado: liga. Pool do IIS parado: liga
    - online sem responder o /health 2 vezes seguidas: reinicia aquele app no pm2
    - checkKey sem responder 3 vezes seguidas (com o SQL ok): recicla o pool do wapi
  Registro em C:\diag\vigia-servidor.log
#>
param([switch]$Instalar, [switch]$Vigiar, [switch]$Status, [switch]$Remover)
$ErrorActionPreference = "Continue"

# ---------- Ajustes deste servidor ----------
$Pm2Home   = "C:\Users\fontinellisolucoes\.pm2"
$Pm2Cmd    = "C:\Users\fontinellisolucoes\AppData\Roaming\npm\pm2.cmd"
$OnlineApps = [ordered]@{ "mc-online" = "http://127.0.0.1:4600/health"; "bs-online" = "http://127.0.0.1:4610/health" }
$SqlService = 'MSSQL$SQLEXPRESS'
$SqlInstance = ".\SQLEXPRESS"
$CheckUrls = [ordered]@{ "https://wapi.marketingcerto.com/checkKey.ashx" = "wapi"; "https://wapi.botsender.net/checkKey.ashx" = "BotSenderWapi" }
$ChromeMaxGB = 3
$CommitMaxPct = 92
# --------------------------------------------

$Dir = "C:\diag"
New-Item -ItemType Directory -Force -Path $Dir | Out-Null
$Log = Join-Path $Dir "vigia-servidor.log"
$StateFile = Join-Path $Dir "vigia-servidor.json"
$TaskName = "Servidor - Vigia geral"

function Write-Log($m) {
  $line = (Get-Date -Format "yyyy-MM-dd HH:mm:ss") + "  " + $m
  Add-Content -Path $Log -Value $line -Encoding UTF8
  Write-Host $line
  try { if ((Get-Item $Log).Length -gt 1MB) { (Get-Content $Log -Tail 3000) | Set-Content $Log -Encoding UTF8 } } catch { }
}

function Get-State {
  $s = @{}
  if (Test-Path $StateFile) {
    try { (Get-Content $StateFile -Raw | ConvertFrom-Json).psobject.Properties | ForEach-Object { $s[$_.Name] = [int]$_.Value } } catch { }
  }
  return $s
}
function Save-State($s) { ($s | ConvertTo-Json -Compress) | Set-Content $StateFile -Encoding UTF8 }
function Bump($s, $k, $ok) { if ($ok) { $s[$k] = 0 } else { $s[$k] = [int]$s[$k] + 1 }; return $s[$k] }

function Get-Mem {
  $os = Get-CimInstance Win32_OperatingSystem
  $pm = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory
  [pscustomobject]@{
    LivreGB   = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
    TotalGB   = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
    CommitPct = [int]$pm.PercentCommittedBytesInUse
  }
}

function Invoke-Pm2($args2) {
  $env:PM2_HOME = $Pm2Home
  $o = & $Pm2Cmd @args2 2>&1 | Out-String
  return $o
}

function Test-Url($u, $timeout) {
  try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec $timeout $u; return ($r.StatusCode -ge 200 -and $r.StatusCode -lt 500) } catch {
    $resp = $_.Exception.Response
    if ($resp -and [int]$resp.StatusCode -lt 500) { return $true }
    return $false
  }
}

function Test-Sql {
  $o = & sqlcmd -S $SqlInstance -E -l 15 -t 15 -h -1 -Q "SET NOCOUNT ON; SELECT 1" 2>&1 | Out-String
  if ($LASTEXITCODE -eq 0) { return $true }
  if ($o -match "Login failed for user") { return $true }
  return $false
}

function Clear-Chrome {
  $all = Get-CimInstance Win32_Process -Filter "Name='chrome.exe'"
  if (-not $all) { return }
  $ids = @{}; Get-Process | ForEach-Object { $ids[$_.Id] = $true }
  foreach ($p in $all) {
    $root = ($p.CommandLine -notmatch "--type=")
    if ($root -and -not $ids.ContainsKey([int]$p.ParentProcessId)) {
      Write-Log ("Chrome orfao fechado (PID " + $p.ProcessId + "): " + (($p.CommandLine -replace '.*--user-data-dir=("?)([^" ]+).*', '$2')))
      & taskkill /T /F /PID $p.ProcessId 2>&1 | Out-Null
    }
  }
  foreach ($p in Get-Process chrome -ErrorAction SilentlyContinue) {
    if ($p.PrivateMemorySize64 -gt ($ChromeMaxGB * 1GB)) {
      Write-Log ("Chrome com " + [math]::Round($p.PrivateMemorySize64 / 1GB, 1) + " GB fechado (PID " + $p.Id + ")")
      & taskkill /F /PID $p.Id 2>&1 | Out-Null
    }
  }
}

if ($Status) {
  "Memoria: " + (Get-Mem | ConvertTo-Json -Compress)
  "Chrome: " + @(Get-Process chrome -ErrorAction SilentlyContinue).Count + " processos, maior = " + [math]::Round(((Get-Process chrome -ErrorAction SilentlyContinue | Measure-Object PrivateMemorySize64 -Maximum).Maximum) / 1MB) + " MB"
  Get-Service $SqlService, W3SVC, WAS -ErrorAction SilentlyContinue | Select-Object Name, Status | Format-Table -AutoSize | Out-String
  "SQL responde: " + (Test-Sql)
  foreach ($k in $OnlineApps.Keys) { "$k /health: " + (Test-Url $OnlineApps[$k] 10) }
  foreach ($k in $CheckUrls.Keys) { "$k : " + (Test-Url $k 20) }
  try { Import-Module WebAdministration -ErrorAction Stop; "Pools parados: " + ((Get-ChildItem IIS:\AppPools | Where-Object { $_.State -ne "Started" } | ForEach-Object { $_.Name }) -join ", ") } catch { }
  Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Format-Table TaskName, State -AutoSize | Out-String
  if (Test-Path $Log) { "Ultimas linhas do vigia:"; Get-Content $Log -Tail 15 }
  exit 0
}

if ($Remover) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue; "Tarefa removida."; exit 0 }

if ($Instalar) {
  $script = $PSCommandPath
  $act = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`" -Vigiar"
  $t1 = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)
  $t2 = New-ScheduledTaskTrigger -AtStartup
  $t2.Delay = "PT3M"
  $pr = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
  $st = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 4) -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName $TaskName -Action $act -Trigger $t1, $t2 -Principal $pr -Settings $st -Force | Out-Null
  Write-Log "Vigia geral instalado (a cada 2 min e ao ligar o servidor)."
  exit 0
}

if ($Vigiar) {
  $s = Get-State

  # 1) Memoria e Chrome
  Clear-Chrome
  $m = Get-Mem
  $hi = Bump $s "mem" ($m.CommitPct -lt $CommitMaxPct)
  if ($hi -ge 2) {
    Write-Log ("Memoria no limite (" + ($m | ConvertTo-Json -Compress) + ") - reiniciando o online")
    foreach ($k in $OnlineApps.Keys) { Invoke-Pm2 @("restart", $k) | Out-Null }
    $s["mem"] = 0
  }

  # 2) Servicos
  foreach ($n in $SqlService, "WAS", "W3SVC") {
    $svc = Get-Service $n -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne "Running") {
      Write-Log "Servico $n estava $($svc.Status) - ligando"
      try { Start-Service $n -ErrorAction Stop } catch { Write-Log "Falha ao ligar $n : $_" }
    }
  }

  # 3) SQL respondendo
  $sqlOk = Test-Sql
  $c = Bump $s "sql" $sqlOk
  if ($c -ge 3) {
    Write-Log "SQL Server sem responder 3 vezes seguidas - reiniciando o servico"
    try { Restart-Service $SqlService -Force -ErrorAction Stop } catch { Write-Log "Falha ao reiniciar o SQL: $_" }
    $s["sql"] = 0
  } elseif ($c -gt 0) { Write-Log "SQL Server nao respondeu ($c/3)" }

  # 4) Pools do IIS
  try {
    Import-Module WebAdministration -ErrorAction Stop
    Get-ChildItem IIS:\AppPools | Where-Object { $_.State -ne "Started" } | ForEach-Object {
      Write-Log ("Pool " + $_.Name + " estava " + $_.State + " - ligando")
      Start-WebAppPool -Name $_.Name
    }
  } catch { }

  # 5) Online (pm2)
  foreach ($k in $OnlineApps.Keys) {
    $c = Bump $s ("on_" + $k) (Test-Url $OnlineApps[$k] 15)
    if ($c -ge 2) {
      Write-Log "$k sem responder 2 vezes seguidas - reiniciando no pm2"
      $o = Invoke-Pm2 @("restart", $k)
      if ($o -match "not found") { Write-Log "$k nao estava no pm2 - pm2 resurrect"; Invoke-Pm2 @("resurrect") | Out-Null }
      $s["on_" + $k] = 0
    }
  }

  # 6) checkKey (so quando o SQL esta ok, senao o problema e o banco)
  if ($sqlOk) {
    foreach ($u in $CheckUrls.Keys) {
      $c = Bump $s ("ck_" + $CheckUrls[$u]) (Test-Url $u 25)
      if ($c -ge 3) {
        Write-Log "$u sem responder 3 vezes seguidas - reciclando o pool $($CheckUrls[$u])"
        try { Restart-WebAppPool -Name $CheckUrls[$u] } catch { Write-Log "Falha ao reciclar: $_" }
        $s["ck_" + $CheckUrls[$u]] = 0
      }
    }
  }

  Save-State $s
  exit 0
}

"Use -Status, -Instalar, -Vigiar ou -Remover."
