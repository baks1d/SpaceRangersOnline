param(
    [string]$Side = 'win',
    [string]$Repo = (Split-Path $PSScriptRoot -Parent)
)
$ErrorActionPreference = 'Stop'
$coord = Join-Path $Repo "coordination\$Side"
$cmds = Join-Path $coord 'commands'
$results = Join-Path $coord 'results'
$profiles = Join-Path $coord 'profiles'
$statePath = Join-Path $coord 'runner-state.json'
New-Item -ItemType Directory -Force $cmds, $results, $profiles | Out-Null

$exe = Join-Path $Repo '.local\win64-x86_64\release\bin\Rangers.exe'
$game = 'D:\GameDev\RangersOnline\SpaceRangersHD_game_data'
$state = @{ pids = @() }
if (Test-Path $statePath) {
    try { $state = Get-Content $statePath -Raw | ConvertFrom-Json } catch {}
}

function Save-State { $state | ConvertTo-Json -Depth 4 | Set-Content $statePath }
function Has-Marker([string]$text, [string]$s) { return $text.Contains($s) }

function Get-BuildInfo {
    if (-not (Test-Path $exe)) { return @{ present = $false } }
    $i = Get-Item $exe
    $bytes = [IO.File]::ReadAllBytes($exe)
    $text = [Text.Encoding]::Latin1.GetString($bytes)
    return @{
        present = $true
        size = $i.Length
        built = $i.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
        ticks = $(Has-Marker $text 'RANGERS_ONLINE_TICKS')
        bind = $(Has-Marker $text 'RANGERS_ONLINE_BIND')
        autoplay = $(Has-Marker $text 'RANGERS_ONLINE_AUTOPLAY')
        smoothing = $(Has-Marker $text 'OnlineSmoothTimerEvent')
        async_turn = $(Has-Marker $text 'Client turn applied')
    }
}

function Get-Status {
    $listener = @()
    Get-NetTCPConnection -LocalPort 27861 -ErrorAction SilentlyContinue |
        ForEach-Object { $listener += @{ state = "$($_.State)"; address = "$($_.LocalAddress)"; pid = $_.OwningProcess } }
    $games = @()
    Get-Process -Name 'Rangers' -ErrorAction SilentlyContinue |
        ForEach-Object { $games += @{ pid = $_.Id; responding = $_.Responding; started = $_.StartTime.ToString('HH:mm:ss') } }
    return @{ build = Get-BuildInfo; listener = $listener; games = $games; time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') }
}

function Write-Result([string]$id, [hashtable]$payload) {
    $payload.id = $id
    $payload.time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $payload | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $results "$id.json")
}

function Wait-Log([string]$path, [string]$needle, [int]$timeoutSec) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        if (Test-Path $path) {
            $txt = Get-Content $path -Raw -ErrorAction SilentlyContinue
            if ($txt -and $txt.Contains($needle)) { return $true }
        }
        Start-Sleep -Seconds 2
    }
    return $false
}

function Start-Side([string]$id, [string]$role, $cmd) {
    $profile = Join-Path $profiles $id
    New-Item -ItemType Directory -Force $profile | Out-Null
    $save = [string]$cmd.save
    if ($save -and (Test-Path $save)) { Copy-Item $save (Join-Path $profile 'AutoSave.sav') -Force }
    $env:SR_USER_DIR = $profile
    $env:RANGERS_ONLINE_ROLE = $role
    if ($cmd.port) { $env:RANGERS_ONLINE_PORT = [string]$cmd.port } else { $env:RANGERS_ONLINE_PORT = '27861' }
    if ($cmd.bind) { $env:RANGERS_ONLINE_BIND = [string]$cmd.bind }
    if ($role -eq 'client') { if ($cmd.host) { $env:RANGERS_ONLINE_HOST = [string]$cmd.host } else { $env:RANGERS_ONLINE_HOST = '127.0.0.1' } }
    $env:RANGERS_ONLINE_AUTOLOAD = if ($save) { $save } else { Join-Path $profile 'AutoSave.sav' }
    $env:RANGERS_ONLINE_AUTOTAKE = '1'
    if ($cmd.ticks) { $env:RANGERS_ONLINE_TICKS = '1' } else { Remove-Item Env:RANGERS_ONLINE_TICKS -ErrorAction SilentlyContinue }
    if ($cmd.autoturn) { $env:RANGERS_ONLINE_AUTOTURN = [string]$cmd.autoturn } else { Remove-Item Env:RANGERS_ONLINE_AUTOTURN -ErrorAction SilentlyContinue }
    if ($cmd.autoplay) { $env:RANGERS_ONLINE_AUTOPLAY = '1' } else { Remove-Item Env:RANGERS_ONLINE_AUTOPLAY -ErrorAction SilentlyContinue }
    $p = Start-Process $exe -ArgumentList @("--game-dir=`"$game`"") -WorkingDirectory (Split-Path $exe) -PassThru
    $state.pids = @($state.pids) + $p.Id
    Save-State
    $log = Join-Path $profile 'rangers-fpc.log'
    $marker = if ($role -eq 'host') { 'Session start role=host' } else { 'Session start role=client' }
    $up = Wait-Log $log $marker 180
    $detail = @{ role = $role; pid = $p.Id; profile = $profile; session_up = $up; listener = ($role -eq 'host' -and $up) }
    if (Test-Path $log) { $detail.log_tail = (Get-Content $log | Select-String -Pattern 'online' | Select-Object -Last 5 | ForEach-Object { $_.Line }) }
    return $detail
}

function Stop-Side {
    foreach ($pidValue in @($state.pids)) {
        Stop-Process -Id $pidValue -Force -ErrorAction SilentlyContinue
    }
    Get-Process -Name 'Rangers' -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe } | Stop-Process -Force -ErrorAction SilentlyContinue
    $state.pids = @()
    Save-State
    return @{ stopped = $true }
}

function Invoke-Action([string]$id, $cmd) {
    $action = [string]$cmd.action
    switch ($action) {
        'status' { Write-Result $id (Get-Status); return }
        'build' {
            if (Get-Process -Name 'Rangers' -ErrorAction SilentlyContinue) {
                Write-Result $id @{ ok = $false; error = 'game process holds Rangers.exe' }; return
            }
            $before = if (Test-Path $exe) { (Get-Item $exe).LastWriteTime } else { $null }
            $log = 'C:\Users\Windows\AppData\Local\Temp\opencode\fpc_side_build.log'
            Push-Location $Repo
            try {
                & powershell -NoLogo -NoProfile -NonInteractive -Command ". './tools/setup-windows.ps1' *> `$null; python tools/build.py --target=win64 --release --rebuild *> '$log'" | Out-Null
            } finally { Pop-Location }
            $after = if (Test-Path $exe) { (Get-Item $exe).LastWriteTime } else { $null }
            $ok = ($before -ne $after) -or ($null -ne $after -and (Get-Content $log -Raw -ErrorAction SilentlyContinue).Contains('Built:'))
            Write-Result $id @{ ok = $ok; build = Get-BuildInfo; log = $log }
            return
        }
        'start_host' { Write-Result $id (Start-Side $id 'host' $cmd); return }
        'start_client' { Write-Result $id (Start-Side $id 'client' $cmd); return }
        'stop' { Write-Result $id (Stop-Side); return }
        default { Write-Result $id @{ ok = $false; error = "unknown action '$action'" } }
    }
}

Write-Output "side runner: $Side ($coord)"
while ($true) {
    $hb = Get-Status
    $hb.side = $Side
    $hb | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $coord 'heartbeat.json')
    Get-ChildItem $cmds -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object {
        $id = $_.BaseName
        try {
            $cmd = Get-Content $_.FullName -Raw | ConvertFrom-Json
            Invoke-Action $id $cmd
        } catch {
            Write-Result $id @{ ok = $false; error = $_.Exception.Message }
        }
        Rename-Item $_.FullName ($_.FullName + '.done') -Force
    }
    Start-Sleep -Seconds 5
}
