# USBKeep

USBKeep is a Windows utility that keeps USB input devices active and periodically reports their connection state. It runs as a hidden background task, sends synthetic Scroll Lock key events at a ten-second interval, and provides a terminal-based live monitor.

The project is distributed as a single self-extracting batch file:

- `usbkeep.bat` contains the command-line entry point and an embedded PowerShell implementation.
- On first use or installation, the script extracts the PowerShell section to `%LOCALAPPDATA%\usbkeep\usbkeep.ps1`.

## Purpose

USBKeep is intended to reduce or prevent USB input-device inactivity on systems that may:

- suspend, disconnect, or enter a low-power state;
- stop responding after a period of inactivity; or
- lose or delay input until a key is pressed.

The daemon sends a pair of Scroll Lock key-down/key-up events every ten seconds. It temporarily checks the Scroll Lock state and restores it with a final tap if the first pair changed the state.

This is a Windows-level input signal, not a USB protocol command or a guarantee that every USB device or system configuration will remain awake.

## Features

- Hidden background daemon
- Automatic start for the current Windows user
- Live console monitor
- Device discovery through Windows PnP APIs
- Keyboard and mouse/HID presence tracking
- Burst, tap, and per-device statistics
- Atomic state updates in `state.json`
- Timestamped event log with automatic log-size limiting
- Single-instance protection
- Command-line status reporting
- Clean per-user installation and uninstallation
- Optional `usbkeep` command shim through `WindowsApps`

## Requirements

- Windows 10 or Windows 11
- Windows PowerShell
- User account permissions for the current user's registry and local application data
- PnP device information access
- A console that supports PowerShell and ANSI-independent console formatting

Administrator access is not required. USBKeep installs only under `HKCU` and `%LOCALAPPDATA%` for the current user.

## Installation

Open **Command Prompt** in the directory containing `usbkeep.bat`, then run:

```bat
usbkeep.bat install
```

Installation performs the following actions:

1. Creates `%LOCALAPPDATA%\usbkeep`.
2. Copies `usbkeep.bat` into the application directory.
3. Extracts `usbkeep.ps1` from the batch file.
4. Creates `launch.vbs` for hidden startup.
5. Adds the application directory to the user's `PATH`.
6. Creates a `USBKeep` entry under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`.
7. Starts the background daemon.

You may need to open a new Command Prompt or terminal session after installation so that the updated user `PATH` is available.

## Usage

Run the live monitor:

```bat
usbkeep
```

Or invoke the batch file directly:

```bat
usbkeep.bat
```

The live monitor refreshes every 500 milliseconds and displays:

- daemon running or stopped status;
- daemon start time and uptime;
- update time;
- signal burst and tap totals;
- detected keyboard count;
- connected and disconnected HID devices;
- recent disappear and return events.

The view refreshes automatically. Press `Q` or `Esc` to leave the monitor.

## Commands

| Command | Description |
| --- | --- |
| `usbkeep.bat` | Ensures the daemon is running and opens the live monitor. |
| `usbkeep.bat install` | Installs USBKeep and enables startup for the current user. |
| `usbkeep.bat uninstall` | Stops USBKeep and removes its per-user installation. |
| `usbkeep.bat status` | Prints installation, daemon, startup, log, and signal status. |

### Status Example

```text
USBKeep : Running
Installed: Yes
Run key  : "wscript.exe" "%LOCALAPPDATA%\usbkeep\launch.vbs"
Log      : C:\Users\<user>\AppData\Local\usbkeep\log.txt (1234 bytes)
Signals  : 123 bursts / 246 taps (1 keyboard(s))
```

## How It Works

The batch file is the public entry point. It stores the extracted PowerShell script in the local application directory and dispatches to one of these actions:

- `init` creates the launcher script.
- `ensure` starts the daemon if it is not already running.
- `install` creates startup and user-path entries.
- `uninstall` removes the daemon, startup entry, shim, and application files.
- `status` reports the installation and runtime state.
- `run` owns the daemon loop.
- `ui` renders the live terminal monitor.

The daemon:

1. Acquires a named Windows mutex to prevent multiple instances.
2. Uses `keybd_event` to send Scroll Lock key-down and key-up events.
3. Sends two taps, waits 100 milliseconds, and sends them again.
4. Checks whether the Scroll Lock lock state changed.
5. Sends a third tap if needed to restore the original state.
6. Waits so the next burst begins approximately ten seconds after its previous start.
7. Enumerates present keyboard and HID input devices through `Get-PnpDevice`.
8. Updates state and logs device disappear/return events.

Device detection considers devices in the PnP classes `Keyboard`, `Mouse`, and `HIDClass`. HID devices are included only when their name appears to represent a keyboard, mouse, pointing device, or HID-compliant input device.

## Installation Layout

The per-user application directory is:

```text
%LOCALAPPDATA%\usbkeep\
```

The directory normally contains:

| File | Purpose |
| --- | --- |
| `usbkeep.bat` | Installed command entry point copied from the source batch file. |
| `usbkeep.ps1` | Extracted PowerShell implementation. |
| `launch.vbs` | Starts the daemon in a hidden window. |
| `log.txt` | Timestamped device disappear/return events. |
| `state.json` | Current daemon counters and device status. |
| `state.json.tmp` | Temporary file used while replacing `state.json`. |

The optional command shim is normally located at:

```text
%LOCALAPPDATA%\Microsoft\WindowsApps\usbkeep.bat
```

The startup entry is stored at:

```text
HKCU\Software\Microsoft\Windows\CurrentVersion\Run\USBKeep
```

No system-wide service or machine-wide registry entry is created.

## Runtime Data

### `state.json`

The state file contains:

- daemon start time;
- last update time;
- total signal bursts;
- total taps;
- keyboard count;
- per-device VID/PID;
- device friendly name;
- presence status;
- signal and tap counters;
- last-seen timestamp.

The file is replaced atomically where the operating system permits it.

### `log.txt`

The log records only PnP disappearance and return events:

```text
2026-12-26 20:10:00 | DISAPPEARED | VID_046D&PID_C52B | USB Receiver
2026-12-26 20:10:20 | RETURNED | VID_046D&PID_C52B | USB Receiver
```

The log is limited to approximately 1 MB. When it grows beyond the limit, USBKeep retains as much recent text as fits within that size.

## Uninstallation

From Command Prompt, run:

```bat
usbkeep.bat uninstall
```

The uninstall process:

- stops PowerShell processes associated with the extracted `usbkeep.ps1`;
- removes the `HKCU` startup entry;
- removes the application directory from the user `PATH`;
- removes the optional `usbkeep.bat` shim;
- deletes the USBKeep application directory and its files.

Open a new terminal after uninstalling because existing terminal processes retain their previous `PATH` environment.

## Troubleshooting

### The status is reported as stopped

Run:

```bat
usbkeep.bat
```

This invokes `ensure` first and then opens the monitor. You can also run:

```bat
usbkeep.bat install
```

to recreate the hidden launcher and startup configuration.

### The `usbkeep` command is not recognized

Check that `%LOCALAPPDATA%\usbkeep` and `%LOCALAPPDATA%\Microsoft\WindowsApps` are available in your user `PATH`, then open a new terminal.

Install again if needed:

```bat
usbkeep.bat install
```

### No devices are detected

Confirm that the device is:

- physically connected;
- recognized by Windows;
- assigned to `Keyboard`, `Mouse`, or `HIDClass`; and
- visible through PnP device enumeration.

The monitor does not enumerate storage devices, network adapters, cameras, or unrelated PnP categories.

### The Scroll Lock indicator changes

USBKeep intentionally detects the initial lock state and sends a corrective tap if the synthetic events change it. However, some virtual machines, remote desktop sessions, device remappers, or accessibility tools may not reflect or isolate keyboard state as expected.

### PowerShell or PnP enumeration reports an error

Inspect:

```text
%LOCALAPPDATA%\usbkeep\log.txt
```

The daemon is designed to continue after individual enumeration or state-write failures. A persistent PnP error may indicate that PowerShell cannot access `Get-PnpDevice` or the Windows PnP provider correctly.

## Privacy and Security

USBKeep:

- does not send network requests;
- does not collect personal or device data beyond local PnP names and VID/PID values;
- does not execute downloaded scripts or code;
- stores counters, timestamps, and device names locally;
- modifies only the current user's startup configuration and user `PATH`;
- uses a named local mutex to prevent duplicate daemon instances.

The synthetic key events are local OS events. Applications in the foreground may receive or observe them while the daemon is running.

## Source Structure

`usbkeep.bat` contains two main parts:

1. A batch-file command dispatcher, installation routine, extraction routine, and status wrapper.
2. An embedded PowerShell script between:

```text
:::PS_BEGIN
...
:::PS_END
```

On extraction, the PowerShell section is written without a UTF-8 byte-order mark to:

```text
%LOCALAPPDATA%\usbkeep\usbkeep.ps1
```

## Limitations

- The utility has no elevated or machine-wide mode.
- Device keepalive behavior depends on Windows and the target hardware.
- It cannot guarantee that firmware, BIOS, USB controllers, or Windows power policies keep every device online.
- The name of a HID device is used to decide whether it belongs in keyboard/mouse-oriented counters.
- The terminal UI is designed for local console use and may not render correctly in every terminal emulator.
- `usbkeep.bat status` checks the startup registry entry and installed batch file; `USBKeep : Running` is derived from the daemon mutex.

