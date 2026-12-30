param(
    [Parameter(Mandatory = $true)]
    [string]$PackageRoot,
    [switch]$ValidateOnly,
    [switch]$NoUi
)
$ErrorActionPreference = 'Stop'
$LogRoot = Join-Path $env:ProgramData 'IrbisNB64Drivers\Logs'
$LogPath = Join-Path $LogRoot 'Driver-Installation.log'
New-Item -ItemType Directory -Path $LogRoot -Force | Out-Null

function Write-Log {
    param([string]$Message)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$Message
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    Write-Host $line
}
function Set-OptionalServiceManual {
    param([Parameter(Mandatory = $true)][string]$ServiceName)

    try {
        $filterName = $ServiceName.Replace("'","''")
        $service = Get-CimInstance -ClassName Win32_Service -Filter ("Name='" + $filterName + "'") -ErrorAction SilentlyContinue
        if ($null -eq $service) {
            Write-Log ("OPTIONAL SERVICE NOT PRESENT: " + $ServiceName)
            return
        }

        # Only convert Automatic to Manual. Never re-enable a Disabled service,
        # and never stop a running graphics/HDCP service in the user's session.
        if ($service.StartMode -notin @('Auto','Automatic')) {
            Write-Log ("OPTIONAL SERVICE UNCHANGED: {0}; StartMode={1}; State={2}" -f $ServiceName,$service.StartMode,$service.State)
            return
        }

        Set-Service -Name $ServiceName -StartupType Manual -ErrorAction Stop
        $after = Get-CimInstance -ClassName Win32_Service -Filter ("Name='" + $filterName + "'") -ErrorAction SilentlyContinue
        if ($null -ne $after) {
            Write-Log ("OPTIONAL SERVICE OPTIMIZED: {0}; StartMode={1}; State={2}" -f $ServiceName,$after.StartMode,$after.State)
        }
    }
    catch {
        Write-Log ("OPTIONAL SERVICE WARNING: {0}; {1}" -f $ServiceName,$_.Exception.Message)
    }
}

function Invoke-ProcessWithTimeout {
    param([string]$FilePath,[string]$Arguments,[int]$TimeoutSeconds = 120)
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FilePath
    $startInfo.Arguments = $Arguments
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    if (-not $process.Start()) { throw "Could not start: $FilePath" }
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        try { $process.Kill() } catch {}
        try { $process.WaitForExit() } catch {}
        throw "Timed out after $TimeoutSeconds seconds: $FilePath"
    }
    $process.WaitForExit()
    return [pscustomobject]@{
        ExitCode = $process.ExitCode
        Output = (($stdoutTask.GetAwaiter().GetResult()) + [Environment]::NewLine + ($stderrTask.GetAwaiter().GetResult())).Trim()
    }
}

try {
    Remove-Item -LiteralPath $LogPath -Force -ErrorAction SilentlyContinue
    Write-Log 'IRBIS NB64 OEM driver installation started.'
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Administrator rights are required.'
    }

    $manifestPath = Join-Path $PackageRoot 'driver-manifest.json'
    if (!(Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw "Driver manifest is missing: $manifestPath" }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($manifest.SchemaVersion -ne 1) { throw 'Unsupported driver manifest schema.' }
    if ($manifest.SourceArchiveSha256 -ne 'E3A71F1E0FD3F95A24FD7B2DB26E5FB63A73F36C43CC5BFE4340CDA209263D58') {
        throw 'Driver source archive hash in the manifest is not the approved Irbis OEM hash.'
    }
    if (-not $ValidateOnly) {
        if ([Environment]::Is64BitOperatingSystem -and $manifest.Platform -ne 'x64') {
            throw 'This installer contains x86 drivers and cannot install them on 64-bit Windows.'
        }
        if (-not [Environment]::Is64BitOperatingSystem -and $manifest.Platform -ne 'Win32') {
            throw 'This installer contains x64 drivers and cannot install them on 32-bit Windows.'
        }
    }

    $packages = @($manifest.Packages)
    if ($packages.Count -eq 0) { throw 'No signed OEM driver packages are present.' }
    foreach ($package in $packages) {
        $infPath = Join-Path $PackageRoot ([string]$package.Inf)
        if (!(Test-Path -LiteralPath $infPath -PathType Leaf)) { throw "INF missing: $infPath" }
        $infText = Get-Content -LiteralPath $infPath -Raw
        foreach ($id in @($package.HardwareIds)) {
            if ($infText.IndexOf([string]$id,[StringComparison]::OrdinalIgnoreCase) -lt 0) {
                throw "Hardware ID declared in manifest is not present in $infPath"
            }
        }
        $packageDirectory = Split-Path -Parent $infPath
        $catalogPath = Join-Path $PackageRoot ([string]$package.Catalog)
        if (!(Test-Path -LiteralPath $catalogPath -PathType Leaf)) {
            throw "Signed CAT file missing for $infPath"
        }
        foreach ($sysName in @($package.SysFiles)) {
            if (@(Get-ChildItem -LiteralPath $packageDirectory -Filter ([string]$sysName) -Recurse -File).Count -eq 0) {
                throw "Required SYS driver file is missing: $sysName"
            }
        }
        foreach ($sysName in @($package.InboxSysFiles)) {
            if ([string]$sysName -ine 'WUDFRd.sys') {
                throw "Unexpected missing package SYS file; it is not an allowed Windows inbox driver: $sysName"
            }
            $inboxPath = Join-Path $env:windir 'System32\drivers\WUDFRd.sys'
            if (!(Test-Path -LiteralPath $inboxPath -PathType Leaf)) {
                throw "Required Windows inbox UMDF driver is missing: $inboxPath"
            }
        }
        Write-Log ("PACKAGE CHECK: {0}; INF={1}; CAT={2}; SYS={3}; InboxSYS={4}" -f $package.Name,$package.Inf,$package.Catalog,(@($package.SysFiles) -join ','),(@($package.InboxSysFiles) -join ','))
    }

    if ($ValidateOnly) {
        Write-Log 'Validation-only mode: no driver packages were installed.'
        exit 0
    }

    $pnputil = Join-Path $env:windir 'System32\pnputil.exe'
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        $nativePnPUtil = Join-Path (Join-Path $env:windir 'Sysnative') 'pnputil.exe'
        if (Test-Path -LiteralPath $nativePnPUtil) { $pnputil = $nativePnPUtil }
    }
    if (!(Test-Path -LiteralPath $pnputil -PathType Leaf)) { throw 'Windows pnputil.exe was not found.' }

    $failures = [System.Collections.Generic.List[string]]::new()
    $rebootRequired = $false
    foreach ($package in $packages) {
        $infPath = Join-Path $PackageRoot ([string]$package.Inf)
        Write-Log ("INSTALLING: {0} ({1})" -f $package.Name,$package.OriginalInf)
        $result = Invoke-ProcessWithTimeout -FilePath $pnputil -Arguments ('/add-driver "' + $infPath + '" /install') -TimeoutSeconds 120
        Write-Log ("PNPUTIL EXIT: {0}" -f $result.ExitCode)
        if ($result.Output) {
            foreach ($line in ($result.Output -split '\r?\n')) { Write-Log ('  ' + $line) }
        }
        if ($result.ExitCode -eq 3010) {
            $rebootRequired = $true
        } elseif ($result.ExitCode -ne 0) {
            $failures.Add("$($package.OriginalInf): pnputil exit $($result.ExitCode)")
        }
    }

    # Keep Intel display acceleration and resolution switching intact, but do not
    # run the optional Control Panel and protected-content HECI helpers at boot.
    # Manual start allows Windows/Intel components to start them when needed.
    Set-OptionalServiceManual -ServiceName 'igfxCUIService2.0.0.0'
    Set-OptionalServiceManual -ServiceName 'cphs'

    try {
        $scan = Invoke-ProcessWithTimeout -FilePath $pnputil -Arguments '/scan-devices' -TimeoutSeconds 45
        Write-Log ("DEVICE SCAN EXIT: {0}; {1}" -f $scan.ExitCode,$scan.Output)
    } catch {
        Write-Log ('DEVICE SCAN WARNING: ' + $_.Exception.Message)
    }

    try {
        $entities = @(Get-CimInstance -ClassName Win32_PnPEntity -OperationTimeoutSec 15 -ErrorAction Stop)
        foreach ($package in $packages) {
            foreach ($id in @($package.HardwareIds)) {
                $matching = @($entities | Where-Object {
                    ([string]$_.PNPDeviceID).StartsWith([string]$id,[StringComparison]::OrdinalIgnoreCase)
                })
                Write-Log ("DEVICE MATCH: {0}; HardwareID={1}; Count={2}" -f $package.Name,$id,$matching.Count)
                foreach ($device in $matching) {
                    Write-Log ("  DEVICE: {0}; PNP={1}; Status={2}; Problem={3}" -f $device.Name,$device.PNPDeviceID,$device.Status,$device.ConfigManagerErrorCode)
                }
            }
        }
        $acpiBattery = @($entities | Where-Object {
            ([string]$_.PNPDeviceID).StartsWith('ACPI\PNP0C0A',[StringComparison]::OrdinalIgnoreCase)
        })
        Write-Log ('ACPI\PNP0C0A devices currently visible: ' + $acpiBattery.Count)
    } catch {
        Write-Log ('PnP inventory warning: ' + $_.Exception.Message)
    }

    $batteries = @(Get-CimInstance -ClassName Win32_Battery -OperationTimeoutSec 10 -ErrorAction SilentlyContinue)
    Write-Log ('Win32_Battery telemetry devices: ' + $batteries.Count)
    foreach ($battery in $batteries) {
        Write-Log ("BATTERY: Name={0}; Charge={1}%; Status={2}; BatteryStatus={3}" -f $battery.Name,$battery.EstimatedChargeRemaining,$battery.Status,$battery.BatteryStatus)
    }

    # The Windows 10 battery-flyout performance slider is shown only while
    # the Balanced plan (or a plan derived from it) is active.
    $powercfg = Join-Path $env:windir 'System32\powercfg.exe'
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        $nativePowerCfg = Join-Path (Join-Path $env:windir 'Sysnative') 'powercfg.exe'
        if (Test-Path -LiteralPath $nativePowerCfg) { $powercfg = $nativePowerCfg }
    }
    $balancedGuid = '381b4222-f694-41f0-9685-ff5bb260df2e'
    $balancedResult = Invoke-ProcessWithTimeout -FilePath $powercfg -Arguments ('/setactive ' + $balancedGuid) -TimeoutSeconds 15
    Write-Log ("BALANCED POWER PLAN: Exit={0}; {1}" -f $balancedResult.ExitCode,$balancedResult.Output)
    if ($balancedResult.ExitCode -ne 0) {
        $failures.Add("Could not activate the Windows Balanced power plan (exit $($balancedResult.ExitCode)).")
    } else {
        $activeResult = Invoke-ProcessWithTimeout -FilePath $powercfg -Arguments '/getactivescheme' -TimeoutSeconds 10
        Write-Log ('ACTIVE POWER PLAN AFTER SETUP: ' + $activeResult.Output)
    }

    # Windows brightness is handled by Monitor.sys through the display miniport
    # brightness interface or the firmware ACPI _BCL/_BCM/_BQC methods.
    $videoAdapters = @(Get-CimInstance -ClassName Win32_VideoController -OperationTimeoutSec 10 -ErrorAction SilentlyContinue)
    foreach ($adapter in $videoAdapters) {
        Write-Log ("DISPLAY ADAPTER: Name={0}; Driver={1}; Version={2}; PNP={3}" -f $adapter.Name,$adapter.AdapterCompatibility,$adapter.DriverVersion,$adapter.PNPDeviceID)
    }
    $brightnessDevices = @(Get-CimInstance -Namespace 'root\WMI' -ClassName WmiMonitorBrightness -OperationTimeoutSec 10 -ErrorAction SilentlyContinue)
    $brightnessMethods = @(Get-CimInstance -Namespace 'root\WMI' -ClassName WmiMonitorBrightnessMethods -OperationTimeoutSec 10 -ErrorAction SilentlyContinue)
    Write-Log ("DISPLAY BRIGHTNESS: WmiMonitorBrightness={0}; WmiMonitorBrightnessMethods={1}" -f $brightnessDevices.Count,$brightnessMethods.Count)
    foreach ($display in $brightnessDevices) {
        Write-Log ("DISPLAY LEVEL: Active={0}; Current={1}%; Instance={2}" -f $display.Active,$display.CurrentBrightness,$display.InstanceName)
    }
    if ($brightnessMethods.Count -eq 0) {
        Write-Log 'WARNING: Windows did not expose a WMI brightness-control interface. Check the Intel graphics driver binding and firmware ACPI brightness methods.'
    }

    if ($failures.Count -gt 0) {
        foreach ($failure in $failures) { Write-Log ('ERROR: ' + $failure) }
        throw 'One or more OEM driver packages could not be staged. See the installation log.'
    }

    # PnPUtil has copied accepted OEM packages into the Windows Driver Store.
    # Verify that every original INF is present before deleting the staging copy.
    $storeResult = Invoke-ProcessWithTimeout -FilePath $pnputil -Arguments '/enum-drivers' -TimeoutSeconds 30
    if ($storeResult.ExitCode -ne 0) {
        throw ("Could not verify the Windows Driver Store; keeping source packages for recovery. " + $storeResult.Output)
    }
    $missingStorePackages = [System.Collections.Generic.List[string]]::new()
    foreach ($package in $packages) {
        if ($storeResult.Output -notmatch [regex]::Escape([string]$package.OriginalInf)) {
            $missingStorePackages.Add([string]$package.OriginalInf)
        }
    }
    if ($missingStorePackages.Count -gt 0) {
        throw ("The following OEM packages were not verified in Driver Store; keeping source files: " + ($missingStorePackages -join ', '))
    }
    try {
        $stagedBytes = (Get-ChildItem -LiteralPath $PackageRoot -Recurse -File -ErrorAction Stop |
            Measure-Object -Property Length -Sum).Sum
        Remove-Item -LiteralPath $PackageRoot -Recurse -Force -ErrorAction Stop
        Write-Log ("LOCAL PACKAGE CACHE REMOVED: {0:N1} MiB; verified packages remain in Windows Driver Store." -f ($stagedBytes / 1MB))
    }
    catch {
        Write-Log ("LOCAL PACKAGE CACHE WARNING: packages are installed, but local files could not be removed: " + $_.Exception.Message)
    }

    if ($rebootRequired) {
        Write-Log 'Windows reported that a restart is required to complete driver installation.'
    }
    if ($batteries.Count -eq 0) {
        Write-Log 'No battery telemetry is exposed yet. A matching ACPI/PMIC device may require a restart; firmware must expose a supported battery device.'
    }
    Write-Log ('INSTALLATION FINISHED. Log: ' + $LogPath)
    exit 0
}
catch {
    Write-Log ('INSTALLATION ERROR: ' + $_.Exception.Message)
    Write-Log ('See full log: ' + $LogPath)
    if (-not $ValidateOnly -and -not $NoUi) {
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            $message = "Driver installation did not complete successfully." + [Environment]::NewLine + [Environment]::NewLine +
                $_.Exception.Message + [Environment]::NewLine + [Environment]::NewLine + "Log: $LogPath"
            [System.Windows.Forms.MessageBox]::Show(
                $message,
                'IRBIS NB64 Driver Installer',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        } catch {}
    }
    exit 1
}
