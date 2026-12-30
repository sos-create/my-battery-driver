[CmdletBinding()]
param(
    [string[]]$ExpectedDriverInf = @(),
    [string[]]$ExpectedHardwareId = @(),
    [string]$ExpectedPowerSchemeGuid = ''
)

$ErrorActionPreference = 'Stop'
$failed = 0
$passed = 0
$skipped = 0

function Pass([string]$Message) {
    $script:passed++
    Write-Host ("PASS: " + $Message)
}
function Skip([string]$Message) {
    $script:skipped++
    Write-Host ("SKIP: " + $Message)
}
function Fail([string]$Message) {
    $script:failed++
    Write-Host ("FAIL: " + $Message)
}

Write-Host 'IRBIS NB64 Windows component integration checks'
Write-Host ("OS: " + [Environment]::OSVersion.VersionString)
Write-Host ("PowerShell: " + $PSVersionTable.PSVersion)

try {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -OperationTimeoutSec 15 -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace([string]$os.Caption)) {
        throw 'Win32_OperatingSystem returned no Windows caption.'
    }
    Pass ("CIM/WMI Win32_OperatingSystem: " + $os.Caption + "; build " + $os.BuildNumber)
} catch {
    Fail ("CIM/WMI connection failed: " + $_.Exception.Message)
}

try {
    $wmiService = Get-Service -Name 'Winmgmt' -ErrorAction Stop
    if ($wmiService.Status -ne 'Running') {
        throw ("Windows Management Instrumentation service is " + $wmiService.Status)
    }
    Pass 'Windows Management Instrumentation service is running.'
} catch {
    Fail ("WMI service check failed: " + $_.Exception.Message)
}

foreach ($serviceName in @('PlugPlay','Power')) {
    try {
        $service = Get-Service -Name $serviceName -ErrorAction Stop
        if ($service.Status -eq 'Running') {
            Pass ("Windows service " + $serviceName + " is running.")
        } else {
            Skip ("Windows service " + $serviceName + " exists but is " + $service.Status + ".")
        }
    } catch {
        Skip ("Windows service " + $serviceName + " could not be queried: " + $_.Exception.Message)
    }
}

try {
    $pnputil = Join-Path $env:windir 'System32\pnputil.exe'
    if (!(Test-Path -LiteralPath $pnputil -PathType Leaf)) {
        throw 'pnputil.exe is missing.'
    }
    $driverStoreOutput = (& $pnputil /enum-drivers 2>&1 | Out-String)
    $pnputilExit = $LASTEXITCODE
    if ($pnputilExit -ne 0) {
        throw ("pnputil /enum-drivers returned " + $pnputilExit + ": " + $driverStoreOutput)
    }
    Pass 'Windows PnPUtil can enumerate the Driver Store.'
    foreach ($inf in $ExpectedDriverInf) {
        if ([string]::IsNullOrWhiteSpace([string]$inf)) { continue }
        if ($driverStoreOutput.IndexOf([string]$inf,[StringComparison]::OrdinalIgnoreCase) -lt 0) {
            Fail ("Expected OEM INF is not listed in Driver Store: " + $inf)
        } else {
            Pass ("Driver Store contains " + $inf + ".")
        }
    }
} catch {
    Fail ("PnPUtil/Driver Store check failed: " + $_.Exception.Message)
}

try {
    $entities = @(Get-CimInstance -ClassName Win32_PnPEntity -OperationTimeoutSec 20 -ErrorAction Stop)
    Pass ("Windows PnP/CIM inventory returned " + $entities.Count + " device entries.")
    foreach ($hardwareId in $ExpectedHardwareId) {
        if ([string]::IsNullOrWhiteSpace([string]$hardwareId)) { continue }
        $matching = @($entities | Where-Object {
            ([string]$_.PNPDeviceID).StartsWith([string]$hardwareId,[StringComparison]::OrdinalIgnoreCase)
        })
        if ($matching.Count -eq 0) {
            Skip ("No physical/virtual device with hardware ID " + $hardwareId + " exists on this CI host.")
            continue
        }
        foreach ($device in $matching) {
            $problemCode = 0
            if ($null -ne $device.ConfigManagerErrorCode) {
                $problemCode = [int]$device.ConfigManagerErrorCode
            }
            if ($problemCode -ne 0) {
                Fail ("PnP device " + $device.PNPDeviceID + " has ConfigManagerErrorCode " + $problemCode + ".")
            } else {
                Pass ("PnP device is healthy: " + $device.PNPDeviceID + ".")
            }
        }
    }

    $acpiBatteryDevices = @($entities | Where-Object {
        ([string]$_.PNPDeviceID).StartsWith('ACPI\PNP0C0A',[StringComparison]::OrdinalIgnoreCase)
    })
    if ($acpiBatteryDevices.Count -gt 0) {
        Pass ("ACPI battery device(s) found: " + $acpiBatteryDevices.Count + ".")
        foreach ($device in $acpiBatteryDevices) {
            if ($null -ne $device.ConfigManagerErrorCode -and [int]$device.ConfigManagerErrorCode -ne 0) {
                Fail ("ACPI battery device has a PnP problem: " + $device.PNPDeviceID)
            }
        }
    } else {
        Skip 'No ACPI PNP0C0A battery device exists on the virtual CI host.'
    }
} catch {
    Fail ("Windows Plug and Play inventory failed: " + $_.Exception.Message)
}

try {
    $batteries = @(Get-CimInstance -ClassName Win32_Battery -OperationTimeoutSec 15 -ErrorAction Stop)
    if ($batteries.Count -eq 0) {
        Skip 'Win32_Battery reports no battery in the virtual CI host; physical charge telemetry needs the Irbis laptop.'
    } else {
        foreach ($battery in $batteries) {
            $charge = $battery.EstimatedChargeRemaining
            if ($null -ne $charge -and ([int]$charge -lt 0 -or [int]$charge -gt 100)) {
                Fail ("Win32_Battery returned an invalid charge level: " + $charge)
            } else {
                Pass ("Win32_Battery telemetry is available: " + $battery.Name + "; charge=" + $charge + "%.")
            }
        }
    }
} catch {
    Skip ("Win32_Battery provider is not available on this host: " + $_.Exception.Message)
}

try {
    if (-not ('IrbisWinPowerApi' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class IrbisWinPowerApi {
    [StructLayout(LayoutKind.Sequential)]
    public struct SYSTEM_POWER_STATUS {
        public byte ACLineStatus;
        public byte BatteryFlag;
        public byte BatteryLifePercent;
        public byte SystemStatusFlag;
        public uint BatteryLifeTime;
        public uint BatteryFullLifeTime;
    }
    [DllImport("kernel32.dll", SetLastError=true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool GetSystemPowerStatus(out SYSTEM_POWER_STATUS status);
}
'@ -ErrorAction Stop
    }
    $nativeStatus = New-Object IrbisWinPowerApi+SYSTEM_POWER_STATUS
    $nativeOk = [IrbisWinPowerApi]::GetSystemPowerStatus([ref]$nativeStatus)
    if (-not $nativeOk) {
        $win32Error = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw ("GetSystemPowerStatus failed with Win32 error " + $win32Error)
    }
    Pass 'Win32 GetSystemPowerStatus API is callable.'
    if ([int]$nativeStatus.BatteryLifePercent -le 100) {
        Pass ("Windows power API reports battery charge " + $nativeStatus.BatteryLifePercent + "%.")
    } else {
        Skip 'Windows power API is reachable, but this host has no battery percentage to report.'
    }
} catch {
    Fail ("Windows power API check failed: " + $_.Exception.Message)
}

try {
    $powercfg = Join-Path $env:windir 'System32\powercfg.exe'
    $activePlan = (& $powercfg /getactivescheme 2>&1 | Out-String)
    $powercfgExit = $LASTEXITCODE
    if ($powercfgExit -ne 0) {
        throw ("powercfg /getactivescheme returned " + $powercfgExit + ": " + $activePlan)
    }
    Pass ("Windows power-plan API is accessible: " + $activePlan.Trim())
    if (-not [string]::IsNullOrWhiteSpace($ExpectedPowerSchemeGuid)) {
        $actualGuid = [regex]::Match($activePlan,'(?i)[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}').Value
        if ($actualGuid -ine $ExpectedPowerSchemeGuid) {
            Fail ("Windows power scheme was changed. Expected " + $ExpectedPowerSchemeGuid + "; found " + $actualGuid + ".")
        } else {
            Pass ("The original Windows power scheme is still active: " + $actualGuid + ".")
        }
    }
} catch {
    Fail ("Windows powercfg check failed: " + $_.Exception.Message)
}

try {
    $video = @(Get-CimInstance -ClassName Win32_VideoController -OperationTimeoutSec 15 -ErrorAction Stop)
    if ($video.Count -eq 0) {
        Skip 'Windows exposes no video-controller telemetry on this host.'
    } else {
        foreach ($adapter in $video) {
            Pass ("Windows video-controller CIM path: " + $adapter.Name + "; driver " + $adapter.DriverVersion + ".")
        }
    }
} catch {
    Fail ("Windows video-controller query failed: " + $_.Exception.Message)
}

try {
    $brightness = @(Get-CimInstance -Namespace 'root\WMI' -ClassName 'WmiMonitorBrightness' -OperationTimeoutSec 10 -ErrorAction Stop)
    $methods = @(Get-CimInstance -Namespace 'root\WMI' -ClassName 'WmiMonitorBrightnessMethods' -OperationTimeoutSec 10 -ErrorAction Stop)
    if ($brightness.Count -gt 0) {
        foreach ($monitor in $brightness) {
            $level = [int]$monitor.CurrentBrightness
            if ($level -lt 0 -or $level -gt 100) {
                Fail ("WMI returned invalid display brightness: " + $level)
            } else {
                Pass ("Windows WMI display-brightness telemetry: " + $level + "%.")
            }
        }
    } else {
        Skip 'root\WMI brightness class is reachable but no compatible monitor instance exists.'
    }
    if ($methods.Count -gt 0) {
        Pass ("Windows exposes WmiMonitorBrightnessMethods for " + $methods.Count + " monitor(s).")
    } else {
        Skip 'No WMI brightness setter instance exists; panel control must be tested on Irbis NB64.'
    }
} catch {
    Skip ("root\WMI monitor brightness provider is not available: " + $_.Exception.Message)
}

foreach ($serviceName in @('igfxCUIService2.0.0.0','cphs')) {
    try {
        $escapedName = $serviceName.Replace("'","''")
        $service = Get-CimInstance -ClassName Win32_Service -Filter ("Name='" + $escapedName + "'") -ErrorAction Stop
        if ($null -eq $service) {
            Skip ("Optional Intel helper service is not installed: " + $serviceName)
        } elseif ($service.StartMode -in @('Auto','Automatic')) {
            Fail ("Optional Intel helper remains Automatic after optimization: " + $serviceName)
        } else {
            Pass ("Optional Intel helper is not forced to start automatically: " + $serviceName + "; mode=" + $service.StartMode + ".")
        }
    } catch {
        Skip ("Optional Intel helper service could not be queried: " + $serviceName + "; " + $_.Exception.Message)
    }
}

if ($failed -gt 0) {
    Write-Host ("WINDOWS COMPONENT CHECK FAILED: passed=" + $passed + "; skipped=" + $skipped + "; failed=" + $failed)
    exit 1
}
Write-Host ("WINDOWS COMPONENT CHECK PASSED: passed=" + $passed + "; skipped=" + $skipped + "; failed=0")
exit 0
