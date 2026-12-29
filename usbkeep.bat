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
if /i "%~1"=="power" goto power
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

:power
if not exist "%PS1%" call :extract
%PS% -File "%PS1%" -Action power
exit /b

:extract
set "USBKEEP_SRC=%~f0"
%PS% -WindowStyle Hidden -Command "& { $f=$env:USBKEEP_SRC; $a=Join-Path $env:LOCALAPPDATA 'usbkeep'; $s=[IO.File]::ReadAllText($f); $m=[regex]::Match($s,'(?s):::PS_BEGIN\r?\n(.*?)\r?\n:::PS_END'); if(-not $m.Success){exit 1}; [IO.File]::WriteAllText((Join-Path $a 'usbkeep.ps1'),$m.Groups[1].Value,(New-Object System.Text.UTF8Encoding($false))) }"
set "USBKEEP_SRC="
if exist "%PS1%" %PS% -WindowStyle Hidden -File "%PS1%" -Action init
exit /b

:::PS_BEGIN
param(
    [ValidateSet('init','run','ensure','install','uninstall','status','ui','power','power-apply')]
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
$UsbSub  = '2a737441-1930-4402-8d77-b2bebba308a3'
$UsbSel  = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'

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

function Test-IsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-UsbDeviceSets {
    $all = @{}
    $kbd = @{}
    $mouse = @{}
    $inst = @{}
    try { $devs = @(Get-PnpDevice -PresentOnly -ErrorAction Stop) }
    catch { return $null }
    foreach ($d in $devs) {
        $cls = [string]$d.Class
        if ($cls -notin @('Keyboard', 'Mouse', 'HIDClass')) { continue }
        $id = [string]$d.InstanceId
        $name = [string]$d.FriendlyName
        if ($cls -eq 'HIDClass' -and $name -notmatch '(?i)keyboard|mouse|pointing|hid-compliant|touch ?pad') { continue }
        if ($id -match '(?i)VID_([0-9A-F]{4}).*?PID_([0-9A-F]{4})') {
            $key = 'VID_' + $Matches[1].ToUpperInvariant() + '&PID_' + $Matches[2].ToUpperInvariant()
        } else {
            $key = $id
        }
        if (-not $all.ContainsKey($key)) { $all[$key] = $name }
        if (-not $inst.ContainsKey($key)) { $inst[$key] = @() }
        if ($inst[$key] -notcontains $id) { $inst[$key] = @($inst[$key] + $id) }
        if ($cls -eq 'Keyboard' -or ($cls -eq 'HIDClass' -and $name -match '(?i)keyboard')) {
            if (-not $kbd.ContainsKey($key)) { $kbd[$key] = $name }
        }
        if ($cls -eq 'Mouse' -or ($cls -eq 'HIDClass' -and $name -match '(?i)mouse|pointing|touch ?pad')) {
            if (-not $mouse.ContainsKey($key)) { $mouse[$key] = $name }
        }
    }
    return @{ All = $all; Keyboards = $kbd; Mice = $mouse; Instances = $inst }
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
            Ok       = [long]$e.Ok
            Blocked  = [long]$e.Blocked
            Taps     = [long]$e.Signals
            LastSeen = [string]$e.LastSeen
        }
    }
    $rows = @($rows | Sort-Object -Property @{Expression={ if ($_.Present) { 0 } else { 1 } }}, @{Expression={ $_.Signals }; Descending=$true}, Key)
    $obj = [pscustomobject]@{
        StartTime     = [string]$Stats.StartTime
        LastUpdate    = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Bursts        = [long]$Stats.Bursts
        Signals       = [long]$Stats.Signals
        Taps          = [long]$Stats.Signals
        HidOk         = [long]$Stats.HidOk
        HidBlocked    = [long]$Stats.HidBlocked
        KeyboardCount = [int]$Stats.KeyboardCount
        MouseCount    = [int]$Stats.MouseCount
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

function Apply-UsbPowerSettings {
    try {
        powercfg /setacvalueindex SCHEME_CURRENT $UsbSub $UsbSel 0 | Out-Null
        powercfg /setdcvalueindex SCHEME_CURRENT $UsbSub $UsbSel 0 | Out-Null
        powercfg /setactive SCHEME_CURRENT | Out-Null
        Write-Output 'Power plan: USB selective suspend disabled (AC and DC).'
    } catch {
        Write-Output ('Power plan: failed (' + $_.Exception.Message + ')')
    }
    $checked = 0
    $changed = 0
    try {
        $keys = @(Get-ChildItem -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB' -Recurse -ErrorAction SilentlyContinue)
        foreach ($k in $keys) {
            $dp = Join-Path $k.PSPath 'Device Parameters'
            if (-not (Test-Path -LiteralPath $dp)) { continue }
            $checked++
            try {
                New-ItemProperty -LiteralPath $dp -Name 'SelectiveSuspendEnabled' -Value ([byte[]]@(0)) -PropertyType Binary -Force -ErrorAction Stop | Out-Null
                foreach ($v in @('EnhancedPowerManagementEnabled', 'AllowIdleIrpInD3')) {
                    if ($null -ne (Get-ItemProperty -LiteralPath $dp -Name $v -ErrorAction SilentlyContinue)) {
                        New-ItemProperty -LiteralPath $dp -Name $v -Value 0 -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
                    }
                }
                $changed++
            } catch {}
        }
        Write-Output ('Device power management: disabled on ' + $changed + ' of ' + $checked + ' USB/HID entries.')
    } catch {
        Write-Output ('Device power management: failed (' + $_.Exception.Message + ')')
    }
    Write-Output 'Replug the affected USB device or restart once if it still drops.'
    try { Write-LogLine ('POWER-FIX | selective suspend off; ' + $changed + '/' + $checked + ' USB entries updated') } catch {}
}

function Start-UsbPowerFix {
    if (Test-IsElevated) {
        Apply-UsbPowerSettings
        return
    }
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-File', ('"' + $PS1 + '"'), '-Action', 'power-apply'
        ) -Verb RunAs -Wait
    } catch {
        Write-Output 'Elevation was cancelled or failed.'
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
            $signals = if ($null -ne $st.Signals) { $st.Signals } else { $st.Taps }
            $ok = if ($null -ne $st.HidOk) { $st.HidOk } else { 0 }
            $mice = if ($null -ne $st.MouseCount) { $st.MouseCount } else { 0 }
            Write-Output ('Signals  : ' + $st.Bursts + ' bursts / ' + $signals + ' HID reports (' + $ok + ' accepted) (' + $st.KeyboardCount + ' keyboard(s), ' + $mice + ' mouse(s))')
        }
    }
    'power' {
        Start-UsbPowerFix
    }
    'power-apply' {
        Apply-UsbPowerSettings
    }
    'run' {
        Initialize-App
        $mutex = Get-OwnedMutex
        if ($null -eq $mutex) { exit 0 }
        try {
            Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class USBKeepHid {
    [DllImport("hid.dll", SetLastError=true)] static extern void HidD_GetHidGuid(out Guid g);
    [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetFeature(IntPtr h, byte[] buf, uint len);
    [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetInputReport(IntPtr h, byte[] buf, uint len);
    [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern IntPtr SetupDiGetClassDevs(ref Guid g, IntPtr e, IntPtr h, uint f);
    [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool SetupDiEnumDeviceInterfaces(IntPtr set, IntPtr dev, ref Guid g, uint idx, ref SP_DEVICE_INTERFACE_DATA data);
    [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool SetupDiGetDeviceInterfaceDetail(IntPtr set, ref SP_DEVICE_INTERFACE_DATA d, IntPtr detail, int size, ref int req, ref SP_DEVINFO_DATA devInfo);
    [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool SetupDiGetDeviceInstanceId(IntPtr set, ref SP_DEVINFO_DATA devInfo, StringBuilder id, int size, ref int req);
    [DllImport("setupapi.dll", SetLastError=true)] static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
    [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern IntPtr CreateFile(string name, uint access, uint share, IntPtr sec, uint creation, uint flags, IntPtr tpl);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool CloseHandle(IntPtr h);
    [StructLayout(LayoutKind.Sequential)] struct SP_DEVICE_INTERFACE_DATA { public int cbSize; public Guid InterfaceClassGuid; public int Flags; public IntPtr Reserved; }
    [StructLayout(LayoutKind.Sequential)] struct SP_DEVINFO_DATA { public int cbSize; public Guid ClassGuid; public int DevInst; public IntPtr Reserved; }

    public static Dictionary<string, List<string>> GetHidPaths() {
        var map = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
        Guid g; HidD_GetHidGuid(out g);
        IntPtr set = SetupDiGetClassDevs(ref g, IntPtr.Zero, IntPtr.Zero, 0x12);
        if (set == IntPtr.Zero || set == new IntPtr(-1)) return map;
        try {
            for (uint i = 0; ; i++) {
                var d = new SP_DEVICE_INTERFACE_DATA(); d.cbSize = Marshal.SizeOf(d);
                if (!SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, ref g, i, ref d)) break;
                var di = new SP_DEVINFO_DATA(); di.cbSize = Marshal.SizeOf(di);
                int req = 0;
                SetupDiGetDeviceInterfaceDetail(set, ref d, IntPtr.Zero, 0, ref req, ref di);
                if (req <= 0) continue;
                IntPtr buf = Marshal.AllocHGlobal(req + 8);
                try {
                    Marshal.WriteInt32(buf, 0, IntPtr.Size == 8 ? 8 : 6);
                    if (!SetupDiGetDeviceInterfaceDetail(set, ref d, buf, req, ref req, ref di)) continue;
                    string path = Marshal.PtrToStringUni(buf + 4);
                    var id = new StringBuilder(512);
                    int idReq = 0;
                    if (!SetupDiGetDeviceInstanceId(set, ref di, id, id.Capacity, ref idReq)) continue;
                    string key = id.ToString();
                    if (!map.ContainsKey(key)) map[key] = new List<string>();
                    map[key].Add(path);
                } finally { Marshal.FreeHGlobal(buf); }
            }
        } finally { SetupDiDestroyDeviceInfoList(set); }
        return map;
    }

    public static int SignalPath(string path) {
        IntPtr h = CreateFile(path, 0xC0000000u, 3u, IntPtr.Zero, 3u, 0u, IntPtr.Zero);
        if (h == IntPtr.Zero || h == new IntPtr(-1)) {
            h = CreateFile(path, 0x80000000u, 3u, IntPtr.Zero, 3u, 0u, IntPtr.Zero);
        }
        if (h == IntPtr.Zero || h == new IntPtr(-1)) return 0;
        try {
            var buf = new byte[16];
            if (HidD_GetFeature(h, buf, (uint)buf.Length)) return 2;
            if (HidD_GetInputReport(h, buf, (uint)buf.Length)) return 2;
            return 1;
        } finally { CloseHandle(h); }
    }
}
'@
            Add-Type -AssemblyName System.Windows.Forms
            Add-Type -AssemblyName System.Drawing
            function Show-UsbUi {
                try { Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $PS1 + '" -Action ui') } catch {}
            }
            function Show-UsbStatus {
                try {
                    $st = Read-State
                    $txt = if ($null -eq $st) { 'No state yet' } else { $st.Bursts.ToString() + ' bursts / ' + $st.Signals.ToString() + ' HID reports' }
                    $notify.ShowBalloonTip(3000, 'USBKeep', $txt, [System.Windows.Forms.ToolTipIcon]::Info)
                } catch {}
            }
            function Invoke-UsbUninstall {
                try { Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $PS1 + '" -Action uninstall') -WindowStyle Hidden } catch {}
            }
            function Invoke-UsbPowerFix {
                try { Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $PS1 + '" -Action power') } catch {}
            }
            $script:stopUsb = $false
            $notify = $null
            $trayIcon = $null
            try {
                $bmp = New-Object System.Drawing.Bitmap(16, 16)
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                $g.Clear([System.Drawing.Color]::Transparent)
                $g.FillEllipse((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(0, 150, 220))), 2, 2, 12, 12)
                $g.DrawEllipse((New-Object System.Drawing.Pen([System.Drawing.Color]::White, 1)), 2, 2, 12, 12)
                $g.Dispose()
                $trayIcon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
                $bmp.Dispose()
                $notify = New-Object System.Windows.Forms.NotifyIcon
                $notify.Icon = $trayIcon
                $notify.Text = 'USBKeep - HID keepalive'
                $notify.Visible = $true
                $menu = New-Object System.Windows.Forms.ContextMenuStrip
                $m = $menu.Items.Add('Show Monitor (UI)'); $m.Add_Click({ Show-UsbUi })
                $m = $menu.Items.Add('Status'); $m.Add_Click({ Show-UsbStatus })
                $m = $menu.Items.Add('Open Log'); $m.Add_Click({ try { Start-Process notepad.exe -ArgumentList ('"' + $Log + '"') } catch {} })
                $menu.Items.Add('-') | Out-Null
                $m = $menu.Items.Add('Disable USB Power Saving (Admin)'); $m.Add_Click({ Invoke-UsbPowerFix })
                $m = $menu.Items.Add('Uninstall'); $m.Add_Click({ Invoke-UsbUninstall })
                $m = $menu.Items.Add('Exit'); $m.Add_Click({ $script:stopUsb = $true })
                $notify.ContextMenuStrip = $menu
                $notify.Add_DoubleClick({ Show-UsbUi })
            } catch {}
            $stats = [pscustomobject]@{
                StartTime     = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
                Bursts        = [long]0
                Signals       = [long]0
                HidOk         = [long]0
                HidBlocked    = [long]0
                KeyboardCount = 0
                MouseCount    = 0
                Devices       = @{}
            }
            $prev = $null
            while ($true) {
                $tick = [DateTime]::UtcNow
                try {
                    $stats.Bursts++
                    $now = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
                    $hidPaths = [USBKeepHid]::GetHidPaths()
                    $sets = Get-UsbDeviceSets
                    if ($null -ne $sets) {
                        $cur = $sets.All
                        $kbd = $sets.Keyboards
                        $mouse = $sets.Mice
                        $inst = $sets.Instances
                        $stats.KeyboardCount = $kbd.Count
                        $stats.MouseCount = $mouse.Count
                        foreach ($k in @($cur.Keys)) {
                            if (-not $stats.Devices.ContainsKey($k)) {
                                $stats.Devices[$k] = @{ Name = $cur[$k]; Present = $true; Signals = [long]0; Ok = [long]0; Blocked = [long]0; LastSeen = $now }
                            }
                            $e = $stats.Devices[$k]
                            $e.Name = $cur[$k]
                            $e.Present = $true
                            $e.LastSeen = $now
                            $sent = 0
                            $ok = 0
                            $blocked = 0
                            foreach ($id in @($inst[$k])) {
                                if (-not $hidPaths.ContainsKey($id)) { continue }
                                foreach ($p in $hidPaths[$id]) {
                                    $r = [USBKeepHid]::SignalPath($p)
                                    if ($r -eq 0) {
                                        $blocked++
                                    } else {
                                        $sent++
                                        if ($r -eq 2) { $ok++ }
                                    }
                                }
                            }
                            $e.Signals += $sent
                            $e.Ok += $ok
                            $e.Blocked += $blocked
                            $stats.Signals += $sent
                            $stats.HidOk += $ok
                            $stats.HidBlocked += $blocked
                        }
                        foreach ($k in @($stats.Devices.Keys)) {
                            if (-not $cur.ContainsKey($k)) { $stats.Devices[$k].Present = $false }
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
                    if ($null -ne $notify) {
                        $tip = 'USBKeep | ' + $stats.Bursts + ' bursts | ' + $stats.Signals + ' HID reports (' + $stats.HidOk + ' ok) | ' + $stats.KeyboardCount + ' kbd / ' + $stats.MouseCount + ' mouse'
                        if ($tip.Length -gt 120) { $tip = $tip.Substring(0, 120) }
                        try { $notify.Text = $tip } catch {}
                    }
                } catch {}
                $wait = 10.0 - ([DateTime]::UtcNow - $tick).TotalSeconds
                $until = [DateTime]::UtcNow.AddSeconds([Math]::Max(0.0, $wait))
                while ([DateTime]::UtcNow -lt $until -and -not $script:stopUsb) {
                    if ($null -ne $notify) { try { [System.Windows.Forms.Application]::DoEvents() } catch {} }
                    Start-Sleep -Milliseconds 100
                }
                if ($script:stopUsb) { break }
            }
        } finally {
            try { if ($null -ne $notify) { $notify.Visible = $false; $notify.Dispose() } } catch {}
            try { if ($null -ne $trayIcon) { $trayIcon.Dispose() } } catch {}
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
                $title = '  USBKeep  |  Live HID Signal Monitor'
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
                    $reports = if ($null -ne $st.Signals) { $st.Signals } else { $st.Taps }
                    $okTotal = if ($null -ne $st.HidOk) { $st.HidOk } else { 0 }
                    $mice = if ($null -ne $st.MouseCount) { $st.MouseCount } else { 0 }
                    Write-Host ('  Started : ' + $st.StartTime + '     Uptime : ' + $upStr + '     Interval : 10 s')
                    Write-Host ('  Update  : ' + $st.LastUpdate + '     Bursts : ' + $st.Bursts + '     Reports : ' + $reports + ' (OK: ' + $okTotal + ')     Keyboards : ' + $st.KeyboardCount + '     Mice : ' + $mice)
                    Write-Host ''
                    Write-Host '  SIGNALS SENT TO DEVICES (USB/HID)' -ForegroundColor Cyan
                    Write-Host ('  ' + ('-' * [Math]::Min($w - 2, 98))) -ForegroundColor DarkCyan
                    $hdr = '  {0,-8} {1,-20} {2,7} {3,6} {4,-8} {5}' -f 'STATE', 'DEVICE KEY', 'REPORTS', 'OK', 'LAST', 'DEVICE'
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
                            $cnt = if ($null -ne $d.Signals) { $d.Signals } else { $d.Taps }
                            $ok = if ($null -ne $d.Ok) { $d.Ok } else { 0 }
                            $keyDisp = Fit-Text ([string]$d.Key) 20
                            $row = '  {0,-8} {1,-20} {2,7} {3,6} {4,-8} {5}' -f $stateTxt, $keyDisp, $cnt, $ok, $seen, $d.Name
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
                Write-Host ('  [Q/Esc] Quit   [P] USB Power Fix (Admin)   State: ' + $State) -ForegroundColor DarkCyan
                try {
                    if ([Console]::KeyAvailable) {
                        $key = [Console]::ReadKey($true)
                        if ($key.Key -eq 'Q' -or $key.Key -eq 'Escape') { break }
                        if ($key.Key -eq 'P') { Start-UsbPowerFix }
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
