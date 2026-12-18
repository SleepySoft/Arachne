#requires -Version 5.1
<#
.SYNOPSIS
    一键启动 Arachne 全系统（Neo4j + PostgreSQL + 后端 + 前端）
#>
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$projectRoot = Split-Path -Parent $PSScriptRoot

function Test-Port($port) {
    $conn = Test-NetConnection -ComputerName localhost -Port $port -WarningAction SilentlyContinue
    return $conn.TcpTestSucceeded
}

function Wait-ForPort($port, $label, $timeoutSec = 60) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) {
        if (Test-Port $port) {
            Write-Host "  $label ready on port $port" -ForegroundColor Green
            return $true
        }
        Start-Sleep -Milliseconds 500
    }
    Write-Host "  $label failed to start within ${timeoutSec}s" -ForegroundColor Red
    return $false
}

# ── Neo4j ──────────────────────────────────────────────
Write-Host "[1/4] Starting Neo4j..." -ForegroundColor Cyan
if (Test-Port 7687) {
    Write-Host "  Neo4j already running on port 7687" -ForegroundColor Yellow
} else {
    $neo4jHome = Join-Path $projectRoot "neo4j-community-5.26.0"
    if (-not (Test-Path $neo4jHome)) {
        Write-Host "  ERROR: Neo4j not found at $neo4jHome" -ForegroundColor Red
        exit 1
    }
    # Start Neo4j in background using Start-Process so the window is hidden
    Start-Process -FilePath "cmd.exe" -ArgumentList "/c `"$neo4jHome\bin\neo4j.bat`" console" -WindowStyle Hidden -WorkingDirectory $neo4jHome
    if (-not (Wait-ForPort 7687 "Neo4j" 30)) { exit 1 }
}

# ── PostgreSQL ─────────────────────────────────────────
Write-Host "[2/4] Starting PostgreSQL..." -ForegroundColor Cyan
if (Test-Port 5433) {
    Write-Host "  PostgreSQL already running on port 5433" -ForegroundColor Yellow
} else {
    $pgsqlHome = Join-Path $projectRoot "postgresql\pgsql"
    if (-not (Test-Path $pgsqlHome)) {
        Write-Host "  ERROR: PostgreSQL not found at $pgsqlHome" -ForegroundColor Red
        exit 1
    }
    $pgCtl = Join-Path $pgsqlHome "bin\pg_ctl.exe"
    $pgData = Join-Path $pgsqlHome "data"
    $pgLog = Join-Path $pgsqlHome "logfile"
    Start-Process -FilePath $pgCtl -ArgumentList "-D `"$pgData`" -l `"$pgLog`" start" -WindowStyle Hidden -WorkingDirectory $pgsqlHome
    if (-not (Wait-ForPort 5433 "PostgreSQL" 30)) { exit 1 }
}

# ── Backend ────────────────────────────────────────────
Write-Host "[3/4] Starting Backend (FastAPI)..." -ForegroundColor Cyan
if (Test-Port 16060) {
    Write-Host "  Backend already running on port 16060" -ForegroundColor Yellow
} else {
    $backendDir = Join-Path $projectRoot "backend"
    $venvPython = Join-Path $backendDir "venv\Scripts\python.exe"
    if (-not (Test-Path $venvPython)) {
        Write-Host "  ERROR: Python venv not found at $venvPython" -ForegroundColor Red
        exit 1
    }
    Start-Process -FilePath $venvPython -ArgumentList "-m uvicorn app.main:app --host 0.0.0.0 --port 16060" -WindowStyle Hidden -WorkingDirectory $backendDir
    if (-not (Wait-ForPort 16060 "Backend" 30)) { exit 1 }
    # Seed data if graph is empty
    try {
        $resp = Invoke-RestMethod -Uri "http://localhost:16060/api/v1/query/stats" -TimeoutSec 5
        if ($resp.total_nodes -eq 0) {
            Write-Host "  Seeding data..." -ForegroundColor DarkGray
            $seedPath = Join-Path $projectRoot "data\seed_industry_graph.json"
            if (Test-Path -LiteralPath $seedPath -PathType Leaf) {
                # Send the checked-in JSON unchanged as UTF-8. PowerShell 5.1
                # does not support the ConvertFrom-Json -Depth option.
                $body = [System.Text.Encoding]::UTF8.GetBytes((Get-Content -LiteralPath $seedPath -Raw -Encoding UTF8))
                Invoke-RestMethod -Uri "http://localhost:16060/api/v1/batches" -Method POST -ContentType "application/json; charset=utf-8" -Body $body -TimeoutSec 30 | Out-Null
                Write-Host "  Seed data loaded" -ForegroundColor Green
            } else {
                Write-Host "  Seed data file missing; leaving the graph empty." -ForegroundColor Yellow
            }
        }
    } catch {
        Write-Host "  Warning: could not seed data: $_" -ForegroundColor Yellow
    }
}

# ── Frontend ───────────────────────────────────────────
Write-Host "[4/4] Starting Frontend (Vite)..." -ForegroundColor Cyan
if (Test-Port 3000) {
    Write-Host "  Frontend already running on port 3000" -ForegroundColor Yellow
} else {
    $frontendDir = Join-Path $projectRoot "frontend"
    # FinanceDashboard embeds this app below /arachne/.  Configure Vite's asset
    # and API roots before it starts so embed.html never requests the host
    # application's /src or /api paths.
    $frontendCommand = 'set "VITE_PUBLIC_BASE=/arachne/" && set "VITE_API_BASE=/arachne/api/v1" && npx vite --host'
    Start-Process -FilePath "cmd.exe" -ArgumentList @("/d", "/c", $frontendCommand) -WindowStyle Hidden -WorkingDirectory $frontendDir
    if (-not (Wait-ForPort 3000 "Frontend" 30)) { exit 1 }
}

# ── Summary ────────────────────────────────────────────
Write-Host ""
Write-Host "All services are running!" -ForegroundColor Green
Write-Host "  Neo4j Browser:  http://localhost:7474"
Write-Host "  PostgreSQL:     localhost:5433"
Write-Host "  Backend API:    http://localhost:16060/api/v1/docs"
Write-Host "  Frontend App:   http://localhost:3000/arachne/"
Write-Host ""
Write-Host "To stop everything, run: .\scripts\stop-all.ps1" -ForegroundColor DarkGray
