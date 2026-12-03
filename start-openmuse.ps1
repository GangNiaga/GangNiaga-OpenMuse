<#
.SYNOPSIS
  OpenMuse Sovereign Autonomous Launcher (Backend API + Web UI)
.DESCRIPTION
  Melancarkan Backend Hono (port 8787) dan Expo Web UI (port 8081)
  secara bebas (independent processes), menunggu API sedia, dan membuka pelayar.
#>
param(
  [switch]$Headless,
  [switch]$NoBrowser,
  [switch]$Stop,
  [switch]$Status,
  [switch]$ApiOnly,
  [int]$ApiPort = 8787,
  [int]$WebPort = 8081,
  [int]$WorkerPort = 8790
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

function Get-PortPid($port) {
  $conn = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($conn) { return $conn.OwningProcess }
  return $null
}

if ($Stop) {
  Write-Host "[OpenMuse] Menghentikan servis OpenMuse..." -ForegroundColor Yellow
  $apiPid = Get-PortPid $ApiPort
  if ($apiPid) { Stop-Process -Id $apiPid -Force -ErrorAction SilentlyContinue; Write-Host "  API dimatikan (PID: $apiPid)" }
  $workerPid = Get-PortPid $WorkerPort
  if ($workerPid) { Stop-Process -Id $workerPid -Force -ErrorAction SilentlyContinue; Write-Host "  Browser Worker dimatikan (PID: $workerPid)" }
  $webPid = Get-PortPid $WebPort
  if ($webPid) { Stop-Process -Id $webPid -Force -ErrorAction SilentlyContinue; Write-Host "  Web UI dimatikan (PID: $webPid)" }
  # Pastikan semua proses berlatar openmuse turut dimatikan secara bersih
  Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like "*openmuse*" -and $_.ProcessId -ne $PID } | ForEach-Object {
    Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
  }
  Write-Host "[OpenMuse] Selesai dihentikan." -ForegroundColor Green
  return
}

if ($Status) {
  $apiPid = Get-PortPid $ApiPort
  $workerPid = Get-PortPid $WorkerPort
  $webPid = Get-PortPid $WebPort
  Write-Host "[OpenMuse] Status Servis:"
  Write-Host "  Backend API    (Port $ApiPort): $(if ($apiPid) { "RUNNING (PID: $apiPid)" } else { "STOPPED" })"
  Write-Host "  Browser Worker (Port $WorkerPort): $(if ($workerPid) { "RUNNING (PID: $workerPid)" } else { "STOPPED" })"
  Write-Host "  Expo Web UI    (Port $WebPort): $(if ($webPid) { "RUNNING (PID: $webPid)" } else { "STOPPED" })"
  return
}

if ($ApiOnly) {
  if ($ApiPort -ne 8787) { throw "Owner local recovery uses port 8787." }
  $existing = Get-PortPid $ApiPort
  if ($existing) {
    $h = Invoke-RestMethod "http://127.0.0.1:8787/api/health" -TimeoutSec 5
    if (-not $h.ok -or $h.mode -ne "sample") { throw "Unexpected API listener; no process stopped." }
    Write-Host "[OpenMuse] Local API already healthy; no restart."
    return
  }
  $running = Get-CimInstance Win32_Process | Where-Object {
    $_.Name -match '^(node|bun)(\.exe)?$' -and
    $_.CommandLine -match 'apps[/\\]server[/\\]src[/\\]index|start-local-api\.mjs'
  }
  if ($running) { throw "An API process may still be starting; inspect it before recovery." }
  $logDir = Join-Path $Root ".openmuse"
  $stamp = Get-Date -Format "yyyyMMdd-HHmmss-fff"
  $node = (Get-Command node -ErrorAction Stop).Source
  $p = Start-Process -FilePath $node -ArgumentList @("--import","tsx","scripts/start-local-api.mjs") -WorkingDirectory $Root -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $logDir "api-recovery-$stamp.out.log") -RedirectStandardError (Join-Path $logDir "api-recovery-$stamp.err.log")
  for ($i = 0; $i -lt 30; $i++) {
    if ($p.HasExited) { throw "OpenMuse API exited; inspect recovery log. No database reset was attempted." }
    try {
      $h = Invoke-RestMethod "http://127.0.0.1:8787/api/health" -TimeoutSec 3
      if ($h.ok -and $h.mode -eq "sample" -and (Get-PortPid 8787) -eq $p.Id) {
        Write-Host "[OpenMuse] Local API recovered, PID $($p.Id). Unattended worker paused."
        return
      }
    } catch {}
    Start-Sleep -Milliseconds 500
  }
  throw "API not healthy within bounded check; inspect logs and running process."
}

# 1. Pastikan .env wujud
$envFile = Join-Path $Root ".env"
if (-not (Test-Path $envFile)) {
  $example = Join-Path $Root ".env.example"
  if (Test-Path $example) {
    Copy-Item $example $envFile
    Write-Host "[OpenMuse] Fail .env dicipta daripada .env.example" -ForegroundColor Cyan
  }
}

# Local sample startup uses the same guarded source launcher as API recovery.
# Never allow a stale compiled build or inherited test DATABASE_URL to replace the owner DB.
$localSample = [bool](Get-Content -LiteralPath $envFile | Where-Object { $_ -match '^\s*WORKSPACE_MODE\s*=\s*sample\s*$' } | Select-Object -First 1)
if ($localSample) {
  if ($ApiPort -ne 8787 -or $WebPort -ne 8081) { throw "The owner local profile uses API 8787 and web 8081." }
  & $PSCommandPath -ApiOnly -NoBrowser
}

# 2. Hentikan port lama jika aktif
$oldApiPid = Get-PortPid $ApiPort
if ($oldApiPid) {
  Write-Host "[OpenMuse] Port $ApiPort sedia aktif (PID $oldApiPid)." -ForegroundColor Cyan
} else {
  Write-Host "[OpenMuse] Melancarkan Backend API pada http://127.0.0.1:$ApiPort..." -ForegroundColor Cyan
  if ($Headless) {
    $cmd = "powershell -WindowStyle Hidden -Command `"cd '$Root'; node --env-file=.env dist/apps/server/src/index.js`""
  } else {
    $cmd = "powershell -NoExit -Command `"cd '$Root'; Write-Host '=== OPENMUSE BACKEND API ===' -ForegroundColor Cyan; node --env-file=.env dist/apps/server/src/index.js`""
  }
  Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{CommandLine = $cmd} | Out-Null
}

# 3. Tunggu sehingga API sedia (Health Check)
$ready = $false
Write-Host "[OpenMuse] Menunggu pengesahan kesediaan API..." -NoNewline
for ($i = 0; $i -lt 20; $i++) {
  Start-Sleep -Seconds 1
  Write-Host "." -NoNewline
  try {
    $res = Invoke-RestMethod -Uri "http://127.0.0.1:$ApiPort/api/health" -TimeoutSec 2 -ErrorAction SilentlyContinue
    if ($res.ok) {
      $ready = $true
      break
    }
  } catch {}
}
Write-Host ""

if ($ready) {
  Write-Host "[OpenMuse] Backend API SIAP & RESPONSIF! (Mode: $($res.mode))" -ForegroundColor Green
} else {
  throw "Backend API is not healthy; inspect logs before starting further services."
}

# 3b. Lancarkan Browser Worker (Port $WorkerPort)
$oldWorkerPid = Get-PortPid $WorkerPort
if ($oldWorkerPid) {
  Write-Host "[OpenMuse] Port Browser Worker $WorkerPort sedia aktif (PID $oldWorkerPid)." -ForegroundColor Cyan
} else {
  Write-Host "[OpenMuse] Melancarkan Browser Worker pada http://127.0.0.1:$WorkerPort..." -ForegroundColor Cyan
  if ($Headless) {
    $cmd = "powershell -WindowStyle Hidden -Command `"cd '$Root'; node --env-file=.env --import tsx apps/worker/src/index.ts`""
  } else {
    $cmd = "powershell -NoExit -Command `"cd '$Root'; Write-Host '=== OPENMUSE BROWSER WORKER ===' -ForegroundColor Yellow; node --env-file=.env --import tsx apps/worker/src/index.ts`""
  }
  Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{CommandLine = $cmd} | Out-Null

  for ($i = 0; $i -lt 15; $i++) {
    Start-Sleep -Seconds 1
    try {
      $wRes = Invoke-RestMethod -Uri "http://127.0.0.1:$WorkerPort/health" -TimeoutSec 2 -ErrorAction SilentlyContinue
      if ($wRes.ok) {
        Write-Host "[OpenMuse] Browser Worker SIAP & RESPONSIF!" -ForegroundColor Green
        break
      }
    } catch {}
  }
}

# 4. Lancarkan Expo Web UI
$oldWebPid = Get-PortPid $WebPort
if ($oldWebPid) {
  Write-Host "[OpenMuse] Port Web UI $WebPort sedia aktif (PID $oldWebPid)." -ForegroundColor Cyan
} else {
  Write-Host "[OpenMuse] Melancarkan Expo Web UI pada http://localhost:$WebPort..." -ForegroundColor Cyan
  if ($Headless) {
    $cmd = "powershell -WindowStyle Hidden -Command `"cd '$Root'; pnpm dev:web`""
  } else {
    $cmd = "powershell -NoExit -Command `"cd '$Root'; Write-Host '=== OPENMUSE EXPO WEB UI ===' -ForegroundColor Magenta; pnpm dev:web`""
  }
  Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{CommandLine = $cmd} | Out-Null
}

# 5. Buka pelayar web
if (-not $NoBrowser) {
  Start-Sleep -Seconds 2
  Start-Process "http://localhost:$WebPort"
}

Write-Host ""
Write-Host "==========================================================" -ForegroundColor Green
Write-Host "  OPENMUSE STARTUP REQUESTED — VERIFY EACH SERVICE" -ForegroundColor Green
Write-Host "  Backend API:    http://127.0.0.1:$ApiPort" -ForegroundColor Cyan
Write-Host "  Browser Worker: http://127.0.0.1:$WorkerPort" -ForegroundColor Cyan
Write-Host "  Web App UI:     http://localhost:$WebPort" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Green
