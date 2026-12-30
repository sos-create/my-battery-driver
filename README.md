# Universal Battery Manager

Windows 10 battery diagnostics and Windows power-plan control. The application reads power information exposed by Windows; it does not invent a hardware battery controller or bypass Windows driver-signature checks.

## Battery driver installation

The optional Intel Battery Management package is a genuine Intel-signed OEM driver for the exact device ID ACPI\INT33FE. It is not a replacement for the Microsoft inbox ACPI Control Method Battery stack.

The installer:
- removes stale files from the previous Universal Battery Manager application folder before copying the new version;
- preserves logs and rollback copies under %ProgramData%\UniversalBatteryManager;
- checks only the Battery-class PnP devices and the exact ACPI\INT33FE instance, rather than crawling every PnP device;
- backs up an already-installed third-party driver package for that exact device before updating it;
- uses pnputil /add-driver /install and Windows' normal driver ranking/signature enforcement; it never uses /force;
- limits the PnPUtil process run time and logs whether the Intel INF was actually bound after installation.

If ACPI\INT33FE is absent, the Intel package is skipped. The Microsoft inbox ACPI/battery drivers remain installed. This is intentional: forcing the Intel INF onto ACPI\PNP0C0A or an unrelated PMIC can break battery reporting or power management.

## Battery reporting and power plans

Windows' taskbar battery indicator and GetSystemPowerStatus rely on a working firmware ACPI battery device and the Windows battery class stack. A laptop that can run from battery is not, by itself, proof that firmware exposes charge telemetry to Windows. The installer cannot create missing ACPI _STA, _BIX, or _BST firmware methods.

The GUI reads the aggregate charge/AC state from Windows and can switch Windows power plans. It does not directly write charger or fuel-gauge registers.

## Logs and rollback

- Installation log: %ProgramData%\UniversalBatteryManager\Logs\ACPI-Battery-Recovery.log
- Driver backup: %ProgramData%\UniversalBatteryManager\Backup\

Send the installation log if the Intel device is not found or Windows does not bind the Intel INF.

## Console commands

- UniversalBatteryManager.exe --help
- UniversalBatteryManager.exe --list-plans
- UniversalBatteryManager.exe --set-plan balanced
- UniversalBatteryManager.exe --set-plan performance
- UniversalBatteryManager.exe --set-plan saver
