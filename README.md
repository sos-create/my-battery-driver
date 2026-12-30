# IRBIS NB64 OEM Driver Installer

This project builds a single Windows installer containing genuine driver packages extracted from the official Irbis NB64 OEM driver archive.

## What the installer does

- Installs Irbis NB64 OEM battery and platform-controller driver packages using Windows PnPUtil.
- Preserves original INF, SYS, and CAT names and vendor package structure.
- Verifies the source archive using a pinned SHA-256 hash during the build.
- Verifies the vendor-signed CAT catalog and its INF/SYS membership before packaging.
- Supports separate x86 and x64 Windows builds.
- Asks Windows to match and bind drivers using normal PnP ranking and signature enforcement.
- Uses the temporary payload under %ProgramData%\IrbisNB64DriverPackages\Packages only during installation. After every INF is verified in the Windows Driver Store, the duplicate payload is deleted to save eMMC space.
- Changes an optional Intel Graphics Control Panel or Content Protection HECI helper from Automatic to Manual only when that service is actually installed as Automatic. It never re-enables Disabled services or forcibly stops a running service. The display kernel driver, Direct3D/OpenGL user-mode drivers, Intel DPTF/PMIC platform components, and Windows inbox ACPI battery stack are preserved.
- Writes the installation report to %ProgramData%\IrbisNB64Drivers\Logs\Driver-Installation.log.

## Driver location and binding

Do not copy SYS files manually into the Windows System32 drivers directory and do not rename INF/SYS/CAT files. The INF describes hardware IDs, services, and file destinations. The CAT validates the package. PnPUtil stages the original package in the Windows Driver Store and asks Windows to install it for matching hardware. Windows manages the final DriverStore FileRepository and service-driver placement.

The installer does not launch the former Universal Battery Manager diagnostic GUI. It installs driver packages only.

## Included OEM package families

The build selects signed packages for Intel Battery Management (ACPI\INT33FE), Intel HD Graphics for the Cherry Trail GPU (PCI\VEN_8086&DEV_22B0), Intel GPIO, Intel I2C, Intel PMIC, and Intel DPTF ACPI / CPU / PCH / ESIF when the OEM package contains a matching architecture and expected device IDs.

The Intel graphics package is included so Windows can use the display miniport brightness-control interface. Windows brightness still depends on the graphics driver or firmware ACPI _BCL/_BCM methods exposing a working control path; the installer logs the video adapter and WMI brightness interfaces it can see.

Windows binds a package only when the hardware IDs match. The installer does not force a driver onto an unrelated device and does not remove Microsoft's inbox ACPI battery drivers.

The installer does not change the active Windows power plan, battery saver, performance slider, or AC/DC power settings. It only reads the current power-plan name for the installation log. You remain in control of Windows battery and performance modes and can change them yourself at any time.

## Separate graphics-only installer

A separate workflow builds `IRBIS-NB64-Intel-HD-Graphics-x64.exe` and `IRBIS-NB64-Intel-HD-Graphics-Win32.exe`. Use the graphics-only package when the battery/platform drivers are already working and only the Intel HD Graphics 400 driver needs to be installed or repaired. It does not remove or reinstall the battery, PMIC, GPIO, I2C or DPTF drivers.

The graphics payload is based on Intel's signed Cherry Trail 15.40.5171 package. The installer keeps the Direct3D, OpenGL, video and OpenCL runtime libraries and checks that Windows stages the signed INF. It writes screen/brightness diagnostics to `%ProgramData%\IrbisNB64Graphics\Logs\Intel-Graphics-Installation.log`.

## Lightweight display control application

The graphics-only installer also installs a small native Win32 application named **IRBIS NB64 Display Control**. It is written in C++ and uses only Windows APIs and the built-in WMI brightness interface; it does not require .NET, Electron, a browser runtime, or a separate redistributable package.

The application provides:
- Screen brightness reading and adjustment through Windows WMI/ACPI when the laptop firmware exposes the required interface.
- Supported display resolution and refresh-rate selection through the Windows display API.
- Active display adapter and device identification.
- A system-tray icon with open, refresh and exit commands.

The application is installed in Program Files and receives a Start Menu shortcut. It does not create an automatic-start entry, background service, scheduled task or polling timer. It uses no periodic CPU time while idle. It replaces common display-control conveniences, not Intel's GPU driver or advanced color/video tuning panels. The signed Intel Direct3D/OpenGL/video components remain responsible for actual hardware acceleration.

## Additional display-control checks

The graphics workflow runs the native display utility in a hidden UI smoke test. It verifies creation of every required control, enumerates supported display modes, reads the current mode, and submits the current mode to Windows with `CDS_TEST` (which does not change the resolution). It also probes WMI brightness read/control interfaces without changing brightness. Missing panel WMI/ACPI support is recorded as a hardware-dependent skip rather than a false pass or an installer failure. The app is launched repeatedly in CI to catch startup/shutdown and resource-lifecycle regressions.

These hosted tests validate the Windows API paths available on the CI runner. They do not prove physical panel brightness control on the Irbis NB64 itself.

## Important limitation

Installing a signed driver cannot create missing firmware ACPI methods. If laptop firmware does not expose a compatible battery/control device, Windows may still show no battery percentage after driver installation. A restart may be needed after GPIO, I2C, or PMIC drivers are installed. The log records which hardware IDs Windows exposes and whether Win32_Battery telemetry appears.


## Low-resource startup mode

The Intel INF package is kept intact and signed; it is not repacked or altered. After installation, the Intel Graphics Control Panel service and Intel Content Protection HECI helper are changed from Automatic to Manual start. This avoids starting optional UI/DRM helpers at every boot while allowing them to be started on demand. The kernel display miniport and Direct3D/OpenGL components remain installed, so normal GPU rendering and resolution changes are not disabled. Intel DPTF platform/thermal packages are left at their OEM defaults because they participate in CPU thermal and power management.

The installer also removes its local staging copy only after pnputil /enum-drivers confirms that all original INF packages are in the Windows Driver Store. This avoids keeping an extra copy of the large graphics payload in ProgramData.

## Build validation

The Windows CI build verifies the pinned OEM archive, CAT signatures, INF/SYS catalog membership (including the graphics package), installer script syntax, and executes the full x64 installation script on an ephemeral Windows runner. The integration test checks PnPUtil exit status, Driver Store contents, preservation of the power plan active before installation, and removal of the duplicate temporary payload. The CI runner is not an Irbis NB64, so it cannot prove binding to the physical laptop or live charge telemetry.


## Windows component integration tests

The CI workflows also run `tests/Test-Windows-Components.ps1` on Windows Server 2022 runners. It checks the live Windows CIM/WMI provider, WMI service, Plug and Play inventory, PnPUtil/Driver Store, native `GetSystemPowerStatus` API, active power scheme, video-controller information, and optional Intel helper service configuration. The OEM workflow additionally verifies that the exact power scheme active before installation remains active afterward, and checks each packaged INF in Driver Store. The graphics workflow verifies the Intel graphics INF after staging it.

The test reports missing physical-hardware interfaces as explicit skips. GitHub-hosted virtual machines do not contain the NB64 battery, Cherry Trail GPU, internal display panel, ACPI/PMIC, GPIO or I2C devices. Therefore zero matching devices, battery telemetry, and brightness WMI instances on CI are not interpreted as successful hardware tests. Those paths still require confirmation on the actual NB64. The display utility's self-test also exercises its Refresh button route, adapter label, tray registration when Explorer exposes it, and display-mode combo item-data mapping; mode changes and brightness writes are never performed by CI.
