# Intel HD Graphics 400 driver for IRBIS NB64

Standalone graphics-only installer based on Intel's official signed legacy graphics package 15.40.5171 (Windows driver 20.19.15.5171).

Target GPU: Intel Cherry Trail / Atom x5-Z8350, PCI\VEN_8086&DEV_22B0.
Target OS: Windows 10 x64 or x86.

## What this installer does

- Installs only the Intel graphics package; it does not reinstall or remove the battery, PMIC, GPIO, I2C, DPTF, or any other drivers.
- Uses the genuine Intel INF/CAT/SYS package. The Intel driver files are not binary-patched or re-signed.
- Verifies the package source ZIP SHA256 and the Intel catalog/INF/kernel driver signatures during the build.
- Verifies that the package retains the Direct3D 10/11/12, OpenGL, video-processing and OpenCL user-mode runtimes. x64 builds retain both x64 and x86 DLLs so 32-bit applications continue to work.
- Adds the driver with Windows PnPUtil, then checks that the Intel display driver version 20.19.15.5171 (or a newer Intel version) is actually bound to PCI\VEN_8086&DEV_22B0.
- If the GPU is not detected or the driver does not bind, installation reports failure and keeps the local package files for diagnosis. Existing drivers are not removed.
- After binding, records the active display mode, PnP device status and Windows brightness WMI interfaces in the installation log. Missing brightness WMI is reported as an ACPI/firmware check, not misreported as a failed graphics installation.
- Removes only its own temporary package staging folder after the driver is confirmed bound and present in the Windows Driver Store.

## Lightweight display-control UI

The standalone installer also installs **IRBIS NB64 Display Control**, a compact C++ Win32 utility. It offers brightness adjustment through WMI/ACPI, supported resolution/refresh-rate selection, active adapter information and a tray menu. It has no external runtime, background service, scheduled task or auto-start entry. Advanced Intel color calibration and video enhancement controls are not reproduced.

## Lightweight design

The package contains the Intel display driver payload only. It does not install Intel Graphics Command Center or update assistants. After binding the GPU, the installer changes only the optional Intel graphics UI and content-protection helper services from Automatic to Manual. It does not stop running services or re-enable disabled services. It does not create its own service or add an application to startup.

The display miniport and Direct3D/OpenGL/video components required for hardware acceleration remain intact. Removing those components would disable functionality or cause Windows to reject the package.

A smaller installer reduces download size; it does not change the GPU's physical capabilities. This package already excludes unrelated setup files where the signed INF permits it. The remaining rendering libraries are retained because removing them can break 32-bit applications, Direct3D, OpenGL, OpenCL or video decode. These DLLs are loaded when applications need them; their total on-disk size is not the same as constant RAM use. With a proper Intel driver, Windows can use GPU acceleration instead of relying on the generic Microsoft Basic Display Adapter.

## Important limits

- Intel lists this 15.40 branch for Cherry Trail and Windows 10, but also states that it has known security issues and receives no further functional or security updates after June 15, 2024. The package is legacy and is supplied as-is.
- Intel recommends checking the laptop OEM package first because manufacturers can customize display drivers.
- Brightness control requires the laptop firmware/ACPI and display driver to expose a supported brightness interface. The graphics installer cannot create missing firmware methods.
- The build CI validates the signed package and installer on GitHub's hosted Windows systems. It cannot prove successful binding on a physical IRBIS NB64 without that exact laptop attached.
