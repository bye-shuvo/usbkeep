@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "APP=%LOCALAPPDATA%\usbkeep"
set "BAT=%APP%\usbkeep.bat"
set "PS1=%APP%\usbkeep.ps1"
set "VBS=%APP%\launch.vbs"
set "LOG=%APP%\log.txt"
set "STATE=%APP%\state.json"
set "PS=powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass"

if /i "%~1"=="install" goto install
if /i "%~1"=="uninstall" goto uninstall
if /i "%~1"=="status" goto status
goto ui

:ui
if not exist "%PS1%" call :extract
%PS% -WindowStyle Hidden -File "%PS1%" -Action ensure
%PS% -File "%PS1%" -Action ui
exit /b

:install
if not exist "%APP%" mkdir "%APP%" >nul 2>&1
if /i not "%~f0"=="%BAT%" copy /y "%~f0" "%BAT%" >nul
call :extract
%PS% -WindowStyle Hidden -File "%PS1%" -Action install
exit /b

:uninstall
if exist "%PS1%" (
    %PS% -WindowStyle Hidden -File "%PS1%" -Action uninstall
) else (
    reg delete "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v USBKeep /f >nul 2>&1
    if exist "%APP%" rmdir /s /q "%APP%" >nul 2>&1
)
exit /b

:status
if not exist "%PS1%" (
    echo USBKeep : Stopped
    echo Installed: No
    echo Run key  : ^(none^)
    echo Log      : %LOG% ^(0 bytes^)
    exit /b
)
%PS% -File "%PS1%" -Action status
exit /b

:extract
set "USBKEEP_SRC=%~f0"
%PS% -WindowStyle Hidden -Command "& { $f=$env:USBKEEP_SRC; $a=Join-Path $env:LOCALAPPDATA 'usbkeep'; $s=[IO.File]::ReadAllText($f); $m=[regex]::Match($s,'(?s):::PS_BEGIN\r?\n(.*?)\r?\n:::PS_END'); if(-not $m.Success){exit 1}; [IO.File]::WriteAllText((Join-Path $a 'usbkeep.ps1'),$m.Groups[1].Value,(New-Object System.Text.UTF8Encoding($false))) }"
set "USBKEEP_SRC="
if exist "%PS1%" %PS% -WindowStyle Hidden -File "%PS1%" -Action init
exit /b

:::PS_BEGIN
param(
    [ValidateSet('init','run','ensure','install','uninstall','status','ui')]
    [string]$Action = 'ui'
)
$ErrorActionPreference = 'Stop'

$App     = Join-Path $env:LOCALAPPDATA 'usbkeep'
$Log     = Join-Path $App 'log.txt'
$State   = Join-Path $App 'state.json'
$PS1     = Join-Path $App 'usbkeep.ps1'
$Bat     = Join-Path $App 'usbkeep.bat'
$VBS     = Join-Path $App 'launch.vbs'
$RunKey  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$RunName = 'USBKeep'
$MtxName = 'Local\USBKeep_SingleInstance'
$Utf8    = New-Object System.Text.UTF8Encoding($false)

function Initialize-App {
    if (-not (Test-Path -LiteralPath $App)) {
        New-Item -ItemType Directory -Path $App -Force | Out-Null
    }
    $lines = @(
        'Set sh = CreateObject("WScript.Shell")'
        ('sh.Run """powershell.exe"" -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File ""' + $PS1.Replace('"', '""') + '"" -Action run", 0, False')
    )
    [IO.File]::WriteAllText($VBS, (($lines -join "`r`n") + "`r`n"), $Utf8)
}

function Get-ShimPath {
    $winApps = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    if (Test-Path -LiteralPath $winApps) { return (Join-Path $winApps 'usbkeep.bat') }
    return $null
}

function Write-Shim {
    $shim = Get-ShimPath
    if ($null -eq $shim) { return }
    $text = @(
        '@echo off'
        'call "%LOCALAPPDATA%\usbkeep\usbkeep.bat" %*'
        'exit /b %ERRORLEVEL%'
    )
    try { [IO.File]::WriteAllText($shim, (($text -join "`r`n") + "`r`n"), $Utf8) } catch {}
}

function Add-UserPath {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @($userPath -split ';' | Where-Object { $_ })
    if ($parts | Where-Object { $_.TrimEnd('\') -ieq $App.TrimEnd('\') }) { return }
    $new = if ($parts.Count -eq 0) { $App } else { (($parts -join ';').TrimEnd(';')) + ';' + $App }
    try { [Environment]::SetEnvironmentVariable('Path', $new, 'User') } catch {}
}

function Remove-UserPath {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @($userPath -split ';' | Where-Object { $_ -and $_.TrimEnd('\') -ine $App.TrimEnd('\') })
    try { [Environment]::SetEnvironmentVariable('Path', ($parts -join ';'), 'User') } catch {}
}

function Test-InstanceRunning {
    try {
        $m = [System.Threading.Mutex]::OpenExisting($MtxName)
        try {
            try { $acquired = $m.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $acquired = $true }
            if ($acquired) { try { $m.ReleaseMutex() } catch {}; return $false }
            return $true
        } finally { $m.Dispose() }
    } catch { return $false }
}

function Get-OwnedMutex {
    $created = $false
    try {
        $m = New-Object System.Threading.Mutex($false, $MtxName, [ref]$created)
    } catch {
        return $null
    }
    try {
        $acquired = $m.WaitOne(0)
    } catch [System.Threading.AbandonedMutexException] {
        $acquired = $true
    } catch {
        try { $m.Dispose() } catch {}
        return $null
    }
    if (-not $acquired) {
        try { $m.Dispose() } catch {}
        return $null
    }
    return $m
}

function Get-UsbDeviceSets {
    $all = @{}
    $kbd = @{}
    try { $devs = @(Get-PnpDevice -PresentOnly -ErrorAction Stop) }
    catch { return $null }
    foreach ($d in $devs) {
        $cls = [string]$d.Class
        if ($cls -notin @('Keyboard', 'Mouse', 'HIDClass')) { continue }
        $inst = [string]$d.InstanceId
        if ($inst -match '(?i)VID_([0-9A-F]{4}).*?PID_([0-9A-F]{4})') {
            $vid = $Matches[1].ToUpperInvariant()
            $pidVal = $Matches[2].ToUpperInvariant()
            $name = [string]$d.FriendlyName
            if ($cls -eq 'HIDClass' -and $name -notmatch '(?i)keyboard|mouse|pointing|hid-compliant') { continue }
            $key = 'VID_' + $vid + '&PID_' + $pidVal
            if (-not $all.ContainsKey($key)) { $all[$key] = $name }
            if ($cls -eq 'Keyboard' -or ($cls -eq 'HIDClass' -and $name -match '(?i)keyboard')) {
                if (-not $kbd.ContainsKey($key)) { $kbd[$key] = $name }
            }
        }
    }
    return @{ All = $all; Keyboards = $kbd }
}

function Write-LogLine {
    param([string]$Text)
    $line = ('{0:yyyy-MM-dd HH:mm:ss} | {1}' -f (Get-Date), $Text) + "`r`n"
    [IO.File]::AppendAllText($Log, $line, $Utf8)
    $len = (Get-Item -LiteralPath $Log).Length
    if ($len -gt 1MB) {
        $txt = [IO.File]::ReadAllText($Log, [Text.Encoding]::UTF8)
        $rows = @($txt -split "`r?`n" | Where-Object { $_.Trim().Length -gt 0 })
        $keep = New-Object 'System.Collections.Generic.List[string]'
        $size = 0
        for ($i = $rows.Count - 1; $i -ge 0; $i--) {
            $b = [Text.Encoding]::UTF8.GetByteCount($rows[$i] + "`r`n")
            if ($size + $b -gt 1MB) { break }
            $keep.Add($rows[$i])
            $size += $b
        }
        $keep.Reverse()
        [IO.File]::WriteAllText($Log, (($keep -join "`r`n") + "`r`n"), $Utf8)
    }
}

function Write-State {
    param($Stats)
    $rows = @()
    foreach ($k in @($Stats.Devices.Keys)) {
        $e = $Stats.Devices[$k]
        $rows += [pscustomobject]@{
            Key      = $k
            Name     = [string]$e.Name
            Present  = [bool]$e.Present
            Signals  = [long]$e.Signals
            Taps     = [long]$e.Taps
            LastSeen = [string]$e.LastSeen
        }
    }
    $rows = @($rows | Sort-Object -Property @{Expression={ if ($_.Present) { 0 } else { 1 } }}, @{Expression={ $_.Signals }; Descending=$true}, Key)
    $obj = [pscustomobject]@{
        StartTime     = [string]$Stats.StartTime
        LastUpdate    = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Bursts        = [long]$Stats.Bursts
        Taps          = [long]$Stats.Taps
        KeyboardCount = [int]$Stats.KeyboardCount
        Devices       = $rows
    }
    $tmp = $State + '.tmp'
    try {
        [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 4 -Compress), $Utf8)
        Move-Item -LiteralPath $tmp -Destination $State -Force -ErrorAction Stop
    } catch {}
}

function Read-State {
    if (-not (Test-Path -LiteralPath $State)) { return $null }
    try { return (Get-Content -LiteralPath $State -Raw -ErrorAction Stop | ConvertFrom-Json) }
    catch { return $null }
}

function Start-Daemon {
    Initialize-App
    if (-not (Test-InstanceRunning)) {
        Start-Process -FilePath 'wscript.exe' -ArgumentList ('"' + $VBS + '"') -WindowStyle Hidden
        for ($i = 0; $i -lt 20; $i++) {
            Start-Sleep -Milliseconds 150
            if (Test-InstanceRunning) { break }
        }
    }
}

function Get-UiWidth {
    try { return [Math]::Max(60, [Console]::WindowWidth) } catch { return 80 }
}

function Fit-Text {
    param([string]$Text, [int]$Max)
    if ($Text.Length -le $Max) { return $Text }
    if ($Max -le 3) { return $Text.Substring(0, $Max) }
    return $Text.Substring(0, $Max - 3) + '...'
}

switch ($Action) {
    'init' {
        Initialize-App
    }
    'ensure' {
        Start-Daemon
    }
    'install' {
        Initialize-App
        Write-Shim
        Add-UserPath
        $runVal = '"wscript.exe" "' + $VBS + '"'
        New-ItemProperty -Path $RunKey -Name $RunName -Value $runVal -PropertyType String -Force | Out-Null
        if (-not (Test-Path -LiteralPath $Log)) { [IO.File]::WriteAllText($Log, '', $Utf8) }
        Start-Daemon
    }
    'uninstall' {
        try {
            Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
                Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine.Contains($PS1) } |
                ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        } catch {}
        Remove-ItemProperty -Path $RunKey -Name $RunName -ErrorAction SilentlyContinue
        Remove-UserPath
        $shim = Get-ShimPath
        if ($null -ne $shim) { Remove-Item -LiteralPath $shim -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 250
        Get-ChildItem -LiteralPath $App -Force -ErrorAction SilentlyContinue |
            ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $App -Force -ErrorAction SilentlyContinue
    }
    'status' {
        $running = Test-InstanceRunning
        $reg = Get-ItemProperty -Path $RunKey -Name $RunName -ErrorAction SilentlyContinue
        $logSize = if (Test-Path -LiteralPath $Log) { (Get-Item -LiteralPath $Log).Length } else { 0 }
        Write-Output ('USBKeep : ' + $(if ($running) { 'Running' } else { 'Stopped' }))
        Write-Output ('Installed: ' + $(if ($null -ne $reg -and (Test-Path -LiteralPath $Bat)) { 'Yes' } else { 'No' }))
        Write-Output ('Run key  : ' + $(if ($null -ne $reg) { $reg.$RunName } else { '(none)' }))
        Write-Output ('Log      : ' + $Log + ' (' + $logSize + ' bytes)')
        $st = Read-State
        if ($null -ne $st) {
            Write-Output ('Signals  : ' + $st.Bursts + ' bursts / ' + $st.Taps + ' taps (' + $st.KeyboardCount + ' keyboard(s))')
        }
    }
    'run' {
        Initialize-App
        $mutex = Get-OwnedMutex
        if ($null -eq $mutex) { exit 0 }
        try {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class USBKeepNative {
    [DllImport("user32.dll")]
    public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
    [DllImport("user32.dll")]
    public static extern uint MapVirtualKey(uint uCode, uint uMapType);
}
'@
            Add-Type -AssemblyName System.Windows.Forms
            $VK = [byte]0x91
            $scan = [byte][USBKeepNative]::MapVirtualKey($VK, 0)
            if ($scan -eq 0) { $scan = [byte]0x46 }
            function Send-ScrollTap {
                [USBKeepNative]::keybd_event($VK, $scan, 0, [UIntPtr]::Zero)
                [USBKeepNative]::keybd_event($VK, $scan, 2, [UIntPtr]::Zero)
            }
            $stats = [pscustomobject]@{
                StartTime     = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
                Bursts        = [long]0
                Taps          = [long]0
                KeyboardCount = 0
                Devices       = @{}
            }
            $prev = $null
            while ($true) {
                $tick = [DateTime]::UtcNow
                try {
                    $before = [System.Windows.Forms.Control]::IsKeyLocked([System.Windows.Forms.Keys]::Scroll)
                    $taps = 0
                    Send-ScrollTap; $taps++
                    Start-Sleep -Milliseconds 100
                    Send-ScrollTap; $taps++
                    Start-Sleep -Milliseconds 40
                    if ([System.Windows.Forms.Control]::IsKeyLocked([System.Windows.Forms.Keys]::Scroll) -ne $before) {
                        Send-ScrollTap; $taps++
                    }
                    $stats.Bursts++
                    $stats.Taps += $taps
                    $now = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
                    $sets = Get-UsbDeviceSets
                    if ($null -ne $sets) {
                        $cur = $sets.All
                        $kbd = $sets.Keyboards
                        $stats.KeyboardCount = $kbd.Count
                        foreach ($k in @($kbd.Keys)) {
                            if (-not $stats.Devices.ContainsKey($k)) {
                                $stats.Devices[$k] = @{ Name = $kbd[$k]; Present = $true; Signals = [long]0; Taps = [long]0; LastSeen = $now }
                            }
                            $e = $stats.Devices[$k]
                            $e.Name = $kbd[$k]
                            $e.Present = $true
                            $e.Signals++
                            $e.Taps += $taps
                            $e.LastSeen = $now
                        }
                        foreach ($k in @($stats.Devices.Keys)) {
                            if (-not $kbd.ContainsKey($k)) { $stats.Devices[$k].Present = $false }
                        }
                        if ($null -ne $prev) {
                            foreach ($k in @($prev.Keys)) {
                                if (-not $cur.ContainsKey($k)) { Write-LogLine ('DISAPPEARED | ' + $k + ' | ' + $prev[$k]) }
                            }
                            foreach ($k in @($cur.Keys)) {
                                if (-not $prev.ContainsKey($k)) { Write-LogLine ('RETURNED | ' + $k + ' | ' + $cur[$k]) }
                            }
                        }
                        $prev = $cur
                    }
                    Write-State $stats
                } catch {}
                $wait = 10.0 - ([DateTime]::UtcNow - $tick).TotalSeconds
                if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]($wait * 1000)) }
            }
        } finally {
            try { $mutex.ReleaseMutex() } catch {}
            try { $mutex.Dispose() } catch {}
        }
    }
    'ui' {
        $oldCursor = $true
        try { $oldCursor = [Console]::CursorVisible; [Console]::CursorVisible = $false } catch {}
        try {
            while ($true) {
                $w = Get-UiWidth
                $running = Test-InstanceRunning
                $st = Read-State
                try { [Console]::Clear() } catch { Clear-Host }
                $width = [Math]::Min($w, 100)
                $bar = '=' * $width
                $title = '  USBKeep  |  Live Signal Monitor'
                $badge = '[DAEMON: ' + $(if ($running) { 'RUNNING' } else { 'STOPPED' }) + ']'
                Write-Host $bar -ForegroundColor DarkCyan
                Write-Host ($title + (' ' * [Math]::Max(1, ($width - $title.Length - $badge.Length))) + $badge) -ForegroundColor Cyan
                Write-Host $bar -ForegroundColor DarkCyan
                if ($null -eq $st) {
                    Write-Host ''
                    Write-Host '  Waiting for background daemon state...' -ForegroundColor Yellow
                    Write-Host '  Run "usbkeep.bat install" if it is not installed.' -ForegroundColor DarkGray
                } else {
                    $up = (Get-Date) - [datetime]$st.StartTime
                    $upStr = '{0:00}:{1:00}:{2:00}' -f [int]$up.TotalHours, $up.Minutes, $up.Seconds
                    Write-Host ('  Started : ' + $st.StartTime + '     Uptime : ' + $upStr + '     Interval : 10 s')
                    Write-Host ('  Update  : ' + $st.LastUpdate + '     Bursts  : ' + $st.Bursts + '     Taps : ' + $st.Taps + '     Keyboards : ' + $st.KeyboardCount)
                    Write-Host ''
                    Write-Host '  SIGNALS SENT TO DEVICES' -ForegroundColor Cyan
                    Write-Host ('  ' + ('-' * [Math]::Min($w - 2, 98))) -ForegroundColor DarkCyan
                    $hdr = '  {0,-8} {1,-20} {2,7} {3,6} {4,-8} {5}' -f 'STATE', 'VID/PID', 'SIGNALS', 'TAPS', 'LAST', 'DEVICE'
                    Write-Host (Fit-Text $hdr ($w - 1)) -ForegroundColor DarkGray
                    Write-Host ('  ' + ('-' * [Math]::Min($w - 2, 98))) -ForegroundColor DarkCyan
                    $devs = @($st.Devices)
                    if ($devs.Count -eq 0) {
                        Write-Host '  (no devices detected yet)' -ForegroundColor DarkGray
                    } else {
                        foreach ($d in $devs) {
                            $stateTxt = if ($d.Present) { 'PRESENT' } else { 'ABSENT' }
                            $seen = $d.LastSeen
                            try { $seen = ([datetime]$d.LastSeen).ToString('HH:mm:ss') } catch {}
                            $row = '  {0,-8} {1,-20} {2,7} {3,6} {4,-8} {5}' -f $stateTxt, $d.Key, $d.Signals, $d.Taps, $seen, $d.Name
                            Write-Host (Fit-Text $row ($w - 1)) -ForegroundColor $(if ($d.Present) { 'Green' } else { 'DarkGray' })
                        }
                    }
                    Write-Host ('  ' + ('-' * [Math]::Min($w - 2, 98))) -ForegroundColor DarkCyan
                    Write-Host ''
                    Write-Host '  RECENT EVENTS (log.txt)' -ForegroundColor Cyan
                    Write-Host ('  ' + ('-' * [Math]::Min($w - 2, 98))) -ForegroundColor DarkCyan
                    $ev = @()
                    if (Test-Path -LiteralPath $Log) {
                        $ev = @(Get-Content -LiteralPath $Log -Tail 6 -ErrorAction SilentlyContinue)
                    }
                    if ($ev.Count -eq 0) {
                        Write-Host '  (no disappear/return events yet)' -ForegroundColor DarkGray
                    } else {
                        foreach ($line in $ev) {
                            $col = if ($line -match 'DISAPPEARED') { 'Yellow' } elseif ($line -match 'RETURNED') { 'Green' } else { 'Gray' }
                            Write-Host ('  ' + (Fit-Text ([string]$line).Trim() ($w - 3))) -ForegroundColor $col
                        }
                    }
                }
                Write-Host ''
                Write-Host ('  [Q/Esc] Quit   [R] Refresh   State: ' + $State) -ForegroundColor DarkCyan
                try {
                    if ([Console]::KeyAvailable) {
                        $key = [Console]::ReadKey($true)
                        if ($key.Key -eq 'Q' -or $key.Key -eq 'Escape') { break }
                    }
                } catch {}
                Start-Sleep -Milliseconds 500
            }
        } finally {
            try { [Console]::CursorVisible = $oldCursor } catch {}
        }
    }
}
:::PS_END
