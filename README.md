# Universal Battery Manager

Windows 10 battery diagnostics, Windows power-plan control, and Intel Cherry Trail battery-controller driver integration.

## Actual driver payload

The installer includes an Intel Battery Management Device driver package for the selected OS architecture (x86 or x64). The build downloads the package, checks that its INF matches ACPI\INT33FE, and verifies the Intel catalog signature and membership of IntelBatteryManagement.sys with Windows SDK SignTool. The build stops rather than packaging an unsigned or mismatched kernel driver.

At installation, the recovery script checks present Plug and Play hardware IDs. It installs the Intel package only when ACPI\INT33FE or ACPI\VEN_INT&DEV_33FE exists. It will not force-bind the driver to another device.

## What this does not prove

Irbis NB64 uses an Intel Atom x5-Z8350 Cherry Trail platform, but that CPU identification alone does not prove the board exposes ACPI\INT33FE. The exact ID must appear in Device Manager / PnP inventory for the Intel driver to bind. If it is absent, the installer skips the Intel driver rather than guessing.

The Intel driver is an Intel-signed original driver, not a newly invented replacement binary. A custom driver for a different battery gauge or embedded controller requires the actual hardware IDs, I2C resources, and controller protocol.

## ACPI battery

The standard Windows ACPI battery path still depends on firmware exposing a Control Method Battery device such as ACPI\PNP0C0A with working _STA, _BIX and _BST methods. The installer rescans devices and logs detected battery devices and Win32_Battery telemetry. It cannot create missing ACPI firmware objects or repair broken firmware methods.

## Installer log

%ProgramData%\UniversalBatteryManager\Logs\ACPI-Battery-Recovery.log

## GUI

Run UniversalBatteryManagerGUI.exe. It displays Windows aggregate battery status, battery-class PnP devices, individual telemetry exposed by the Windows Battery Class interface, and the active Windows power plan. Refresh is automatic every five seconds. Power buttons request the matching built-in Windows power scheme.

## Console commands

- UniversalBatteryManager.exe --help
- UniversalBatteryManager.exe --list-plans
- UniversalBatteryManager.exe --set-plan balanced
- UniversalBatteryManager.exe --set-plan performance
- UniversalBatteryManager.exe --set-plan saver
