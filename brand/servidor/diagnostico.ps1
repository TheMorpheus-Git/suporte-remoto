<#
  Diagnostico do servidor (so le, nao muda nada).
  Uso (PowerShell como administrador):
    Set-ExecutionPolicy -Scope Process Bypass -Force
    .\diagnostico.ps1
  Gera C:\diag\diagnostico-AAAAMMDD-HHMM.txt (mande esse arquivo).
#>
$ErrorActionPreference = "Continue"
New-Item -ItemType Directory -Force -Path C:\diag | Out-Null
$out = "C:\diag\diagnostico-" + (Get-Date -Format "yyyyMMdd-HHmm") + ".txt"
$since = (Get-Date).AddDays(-3)

function Sec($t) { "`r`n==================== $t ====================" }
function Tbl { param([Parameter(ValueFromPipeline = $true)]$x) begin { $a = @() } process { $a += $x } end { ($a | Format-Table -AutoSize | Out-String -Width 400).TrimEnd() } }
function Short($s, $n) { if ($null -eq $s) { return "" }; $s = ($s -replace "\s+", " ").Trim(); if ($s.Length -gt $n) { $s.Substring(0, $n) + "..." } else { $s } }

& {
  Sec "MAQUINA"
  $os = Get-CimInstance Win32_OperatingSystem
  "Agora:           " + (Get-Date)
  "Ligado desde:    " + $os.LastBootUpTime
  "Windows:         " + $os.Caption + " " + $os.Version
  "Memoria total:   " + [math]::Round($os.TotalVisibleMemorySize / 1MB, 1) + " GB"
  "Memoria livre:   " + [math]::Round($os.FreePhysicalMemory / 1MB, 1) + " GB"
  "CPUs:            " + (Get-CimInstance Win32_ComputerSystem).NumberOfLogicalProcessors
  $pf = Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue
  if ($pf) { "Arquivo de paginacao: " + (($pf | ForEach-Object { $_.Name + " " + $_.AllocatedBaseSize + " MB (uso pico " + $_.PeakUsage + " MB)" }) -join "; ") }

  Sec "DISCOS"
  Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | Select-Object DeviceID, @{n = 'TotalGB'; e = { [math]::Round($_.Size / 1GB, 1) } }, @{n = 'LivreGB'; e = { [math]::Round($_.FreeSpace / 1GB, 1) } } | Tbl

  Sec "MEMORIA POR PROGRAMA (soma por nome)"
  Get-Process | Group-Object ProcessName | ForEach-Object {
    [pscustomobject]@{ Programa = $_.Name; Qtd = $_.Count; MemoriaMB = [math]::Round((($_.Group | Measure-Object WorkingSet64 -Sum).Sum) / 1MB) }
  } | Sort-Object MemoriaMB -Descending | Select-Object -First 20 | Tbl

  Sec "DESLIGAMENTOS E REINICIOS (3 dias)"
  try {
    Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41, 1074, 1076, 6005, 6006, 6008, 1001; StartTime = $since } -ErrorAction Stop |
      Select-Object TimeCreated, Id, ProviderName, @{n = 'Mensagem'; e = { Short $_.Message 260 } } | Tbl
  } catch { "(nenhum)" }

  Sec "FALTA DE MEMORIA (Resource-Exhaustion, 3 dias)"
  try {
    Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Resource-Exhaustion-Detector'; StartTime = $since } -ErrorAction Stop |
      Select-Object TimeCreated, Id, @{n = 'Mensagem'; e = { Short $_.Message 400 } } | Tbl
  } catch { "(nenhum)" }

  Sec "SERVICOS QUE PARARAM SOZINHOS (3 dias)"
  try {
    Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 7031, 7034, 7022, 7023, 7024; StartTime = $since } -ErrorAction Stop |
      Select-Object TimeCreated, Id, @{n = 'Mensagem'; e = { Short $_.Message 260 } } | Tbl
  } catch { "(nenhum)" }

  Sec "IIS - POOLS COM FALHA (WAS, 3 dias)"
  try {
    Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WAS'; StartTime = $since } -ErrorAction Stop |
      Where-Object { $_.Level -le 3 } | Select-Object -First 40 TimeCreated, Id, @{n = 'Mensagem'; e = { Short $_.Message 260 } } | Tbl
  } catch { "(nenhum)" }

  Sec "ERROS DE APLICATIVOS (2 dias) - quantidade por origem"
  $appErr = @()
  try { $appErr = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2; StartTime = (Get-Date).AddDays(-2) } -ErrorAction Stop } catch { }
  $appErr | Group-Object ProviderName | Sort-Object Count -Descending | Select-Object Count, Name | Tbl

  Sec "ERROS DE APLICATIVOS - ultimos 40"
  $appErr | Select-Object -First 40 TimeCreated, ProviderName, Id, @{n = 'Mensagem'; e = { Short $_.Message 300 } } | Tbl

  Sec "SQL SERVER - SERVICOS"
  Get-CimInstance Win32_Service | Where-Object { $_.Name -like "MSSQL*" -or $_.Name -like "SQL*" } | Select-Object Name, State, StartMode, StartName | Tbl

  Sec "SQL SERVER - MEMORIA MAXIMA E ERRORLOG"
  $inst = Get-CimInstance Win32_Service | Where-Object { $_.Name -eq "MSSQLSERVER" -or $_.Name -like 'MSSQL$*' }
  foreach ($s in $inst) {
    $srv = if ($s.Name -eq "MSSQLSERVER") { "." } else { ".\" + $s.Name.Substring(6) }
    "Instancia: $srv"
    if (Get-Command sqlcmd -ErrorAction SilentlyContinue) {
      sqlcmd -S $srv -E -l 10 -h -1 -W -Q "SET NOCOUNT ON; SELECT name + ' = ' + CAST(value_in_use AS varchar(20)) FROM sys.configurations WHERE name IN ('max server memory (MB)','min server memory (MB)'); SELECT 'conexoes = ' + CAST(COUNT(*) AS varchar(20)) FROM sys.dm_exec_sessions; SELECT 'memoria em uso MB = ' + CAST(physical_memory_in_use_kb/1024 AS varchar(20)) FROM sys.dm_os_process_memory;" 2>&1
    } else { "(sqlcmd nao encontrado)" }
    $exe = ($s.PathName -replace '"', '') -replace '\\Binn\\.*$', ''
    $log = Join-Path $exe "Log\ERRORLOG"
    if (Test-Path $log) {
      "--- ultimas linhas importantes do ERRORLOG ($log)"
      Get-Content $log -Tail 400 | Where-Object { $_ -match "error|fail|memory|timeout|deadlock|shut|start|login failed|I/O|stack" } | Select-Object -Last 40
    }
  }

  Sec "IIS - POOLS E SITES"
  try {
    Import-Module WebAdministration -ErrorAction Stop
    Get-ChildItem IIS:\AppPools | Select-Object Name, State, managedRuntimeVersion, @{n = 'Inicio'; e = { $_.startMode } },
      @{n = 'FalhaRapida'; e = { $_.failure.rapidFailProtection } }, @{n = 'Ocioso'; e = { $_.processModel.idleTimeout } },
      @{n = 'Reciclar'; e = { $_.recycling.periodicRestart.time } } | Tbl
    Get-ChildItem IIS:\Sites | Select-Object Name, State, applicationPool, @{n = 'Enderecos'; e = { ($_.bindings.Collection | ForEach-Object { $_.protocol + " " + $_.bindingInformation }) -join " | " } } | Tbl
  } catch { "WebAdministration indisponivel: $_" }
  Get-Service W3SVC, WAS -ErrorAction SilentlyContinue | Select-Object Name, Status, StartType | Tbl

  Sec "ONLINE (pm2 / node)"
  "pm2: " + ((Get-Command pm2 -ErrorAction SilentlyContinue).Source)
  Get-CimInstance Win32_Process -Filter "Name='node.exe'" | ForEach-Object {
    $o = Invoke-CimMethod -InputObject $_ -MethodName GetOwner -ErrorAction SilentlyContinue
    [pscustomobject]@{ PID = $_.ProcessId; Usuario = ($o.Domain + "\" + $o.User); MemMB = [math]::Round($_.WorkingSetSize / 1MB); Inicio = $_.CreationDate; Comando = (Short $_.CommandLine 160) }
  } | Tbl
  Get-CimInstance Win32_Service | Where-Object { $_.Name -like "*pm2*" -or $_.PathName -like "*pm2*" -or $_.PathName -like "*node*" } | Select-Object Name, State, StartMode, StartName, PathName | Tbl
  Get-ScheduledTask | Where-Object { $_.TaskName -like "*pm2*" -or (($_.Actions | ForEach-Object { $_.Execute + " " + $_.Arguments }) -join " ") -like "*pm2*" } | Select-Object TaskName, State | Tbl
  foreach ($p in 4600, 4610) {
    try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 "http://127.0.0.1:$p/health"; "porta $p /health: " + $r.StatusCode + " " + (Short $r.Content 200) } catch { "porta $p /health: FALHOU - " + $_.Exception.Message }
  }
  $pm2home = @($env:PM2_HOME, (Join-Path $env:USERPROFILE ".pm2"), "C:\Windows\System32\config\systemprofile\.pm2", "C:\ProgramData\pm2\home") | Where-Object { $_ -and (Test-Path $_) }
  foreach ($h in $pm2home) {
    "PM2_HOME encontrado: $h  (dump.pm2: " + (Test-Path (Join-Path $h "dump.pm2")) + ")"
    $lg = Join-Path $h "pm2.log"
    if (Test-Path $lg) { "--- ultimas linhas do pm2.log"; Get-Content $lg -Tail 30 }
  }

  Sec "INICIO AUTOMATICO (Run e tarefas fora da Microsoft)"
  Get-ItemProperty HKLM:\Software\Microsoft\Windows\CurrentVersion\Run, HKCU:\Software\Microsoft\Windows\CurrentVersion\Run -ErrorAction SilentlyContinue | Format-List | Out-String -Width 300
  Get-ScheduledTask | Where-Object { $_.TaskPath -eq "\" } | Select-Object TaskName, State, @{n = 'Usuario'; e = { $_.Principal.UserId } } | Tbl

  Sec "WINDOWS UPDATE - REINICIO AUTOMATICO"
  Get-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" -ErrorAction SilentlyContinue | Format-List | Out-String -Width 300
  Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings" -ErrorAction SilentlyContinue | Select-Object ActiveHoursStart, ActiveHoursEnd | Format-List | Out-String

  Sec "TESTES DE FORA (pelo nome)"
  foreach ($u in "https://wapi.marketingcerto.com/checkKey.ashx", "https://wapi.botsender.net/checkKey.ashx", "https://atendimento.marketingcerto.com/", "https://online.marketingcerto.com/health") {
    try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 20 $u; "$u -> " + $r.StatusCode } catch { "$u -> FALHOU: " + $_.Exception.Message }
  }
} *>&1 | Out-File -FilePath $out -Encoding UTF8 -Width 400

Write-Host "Pronto: $out"
notepad $out
