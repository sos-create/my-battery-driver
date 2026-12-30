# Universal Battery Manager

Windows 10 battery diagnostics, Windows power-plan control, and ACPI battery recovery installer.

## What Setup.exe does

UniversalBatteryManager-Setup-x64.exe (or the Win32 build) installs the CLI and GUI, then runs the ACPI battery recovery script as administrator.

The recovery step uses the Microsoft inbox Windows battery package (%windir%\INF\cmbatt.inf and the Windows ACPI battery driver, including CmBatt.sys). It asks PnPUtil to stage the inbox package and re-enumerate Plug and Play devices. If an ACPI Control Method Battery device is present but has a PnP error, it attempts to restart that PnP node and checks again.

This is not a custom third-party kernel driver. It deliberately does not install an unsigned or fabricated .sys file. For a standard ACPI battery, Windows expects firmware to expose a device with ACPI battery IDs ACPI\PNP0C0A or ACPI\VEN_PNP&DEV_0C0A and valid ACPI battery methods. A software installer cannot manufacture missing firmware methods or safely guess a proprietary SMBus/EC protocol.

The installer writes a recovery log to:
%ProgramData%\UniversalBatteryManager\Logs\ACPI-Battery-Recovery.log

## What it can and cannot repair

- Can repair: a standard ACPI battery device that exists in firmware but is not correctly enumerated or bound to the inbox Windows battery package.
- Can diagnose: missing ACPI\PNP0C0A, PnP problem codes, missing Windows inbox files, and missing Windows battery telemetry.
- Cannot repair by itself: an ACPI device that firmware does not expose, broken _STA / _BIX / _BST firmware methods, or a proprietary controller that needs a model-specific driver.

ACPI defines PNP0C0A as the Control Method Battery hardware ID. The firmware supplies static battery information and live status through ACPI methods; Windows consumes those through its battery subsystem.

## GUI

Run UniversalBatteryManagerGUI.exe. It displays Windows aggregate battery status, battery-class PnP devices, individual telemetry exposed by the Windows Battery Class interface, and the active Windows power plan. Refresh is automatic every five seconds. Power buttons request the matching built-in Windows power scheme.

## Console commands

- UniversalBatteryManager.exe --help
- UniversalBatteryManager.exe --list-plans
- UniversalBatteryManager.exe --set-plan balanced
- UniversalBatteryManager.exe --set-plan performance
- UniversalBatteryManager.exe --set-plan saver

## Hardware-specific drivers

SMBus, I2C, USB/HID and embedded-controller devices are identified for diagnostics only. A vendor-specific driver is only added after the exact hardware IDs and controller protocol are verified. No battery-controller registers are written by this project.
