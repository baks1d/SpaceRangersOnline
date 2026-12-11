$ErrorActionPreference = 'SilentlyContinue'
$exe = 'D:\GameDev\RangersOnline\reference\SpaceRangersHD_FPC\.local\win64-x86_64\release\bin\Rangers.exe'
$log = Join-Path $env:TEMP 'opencode\rangers-online-live\host5\rangers-fpc.log'

Write-Output '=== CURRENT WINDOWS BUILD ==='
$item = Get-Item $exe
Write-Output ("exe: {0}" -f $item.FullName)
Write-Output ("size: {0}" -f $item.Length)
Write-Output ("built: {0}" -f $item.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))

Write-Output ''
Write-Output '=== BUILD FEATURES (string markers) ==='
$bytes = [IO.File]::ReadAllBytes($exe)
$text = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
$text16 = [Text.Encoding]::Unicode.GetString($bytes)
function HasMarker([string]$s) { return $text.Contains($s) }
Write-Output ("ticks:      {0}" -f $(HasMarker 'RANGERS_ONLINE_TICKS'))
Write-Output ("bind:       {0}" -f $(HasMarker 'RANGERS_ONLINE_BIND'))
Write-Output ("autoplay:   {0}" -f $(HasMarker 'RANGERS_ONLINE_AUTOPLAY'))
Write-Output ("autoturn:   {0}" -f $(HasMarker 'AutoTurn begin'))
Write-Output ("graphic sync: {0}" -f $(HasMarker 'graphic='))
Write-Output ("async turn: {0}" -f $(HasMarker 'Client turn applied'))
Write-Output ("profile:    {0}" -f $text16.Contains('ONLINE SERVER'))

Write-Output ''
Write-Output '=== HOST LISTENER 27861 ==='
$conn = Get-NetTCPConnection -LocalPort 27861 -ErrorAction SilentlyContinue
if ($conn) {
    $conn | Select-Object State, LocalAddress, LocalPort, RemoteAddress, RemotePort, OwningProcess | Format-Table -AutoSize | Out-String -Width 200
    $owner = ($conn | Select-Object -First 1).OwningProcess
    $p = Get-Process -Id $owner -ErrorAction SilentlyContinue
    Write-Output ("listener process: {0} (pid {1})" -f $p.ProcessName, $owner)
} else {
    Write-Output 'not listening'
}

Write-Output ''
Write-Output '=== ONLINE GAMES RUNNING ==='
Get-Process -Name 'Rangers' -ErrorAction SilentlyContinue | Select-Object Id, StartTime, Responding, MainWindowTitle | Format-Table -AutoSize | Out-String -Width 200

Write-Output ''
Write-Output '=== RECENT HOST LOG (online) ==='
Get-ChildItem (Join-Path $env:TEMP 'opencode\rangers-online-live') -Directory -Filter 'host*' -ErrorAction SilentlyContinue |
    ForEach-Object {
        $f = Join-Path $_.FullName 'rangers-fpc.log'
        if (Test-Path $f) {
            Write-Output ("--- {0} ---" -f $_.Name)
            Get-Content $f | Select-String -Pattern 'online|Screen=TfStarMap' | Select-Object -Last 6 | ForEach-Object { $_.Line }
        }
    }

Write-Output ''
Write-Output '=== JOURNAL MTIME ==='
$j = 'D:\GameDev\RangersOnline\reference\SpaceRangersHD_FPC\docs\ONLINE_DEV_JOURNAL.md'
if (Test-Path $j) {
    Get-Item $j | Select-Object LastWriteTime, Length | Format-List
}
