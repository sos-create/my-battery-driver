# Universal Battery Manager - safe Intel ACPI battery-device installer.
# The package is installed only when a present device exposes an ID declared by its INF.
$ErrorActionPreference = 'Stop'
$LogRoot = Join-Path $env:ProgramData 'UniversalBatteryManager\Logs'
$LogPath = Join-Path $LogRoot 'ACPI-Battery-Recovery.log'
$IntelInf = Join-Path $PSScriptRoot 'IntelBatteryManagement\IntelBatteryManagement.inf'
New-Item -ItemType Directory -Path $LogRoot -Force | Out-Null

function Write-Log {
    param([Parameter(Mandatory = $true)][string]$Message)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    Write-Host $Message
}
function Stop-Recovery {
    param([Parameter(Mandatory = $true)][string]$Message, [Parameter(Mandatory = $true)][int]$Code)
    Write-Log $Message
    Write-Log "Log: $LogPath"
    exit $Code
}
function Get-DeviceIds {
    param([Parameter(Mandatory = $true)][string]$InstanceId)
    $ids = [System.Collections.Generic.List[string]]::new()
    foreach ($key in @('DEVPKEY_Device_HardwareIds','DEVPKEY_Device_CompatibleIds')) {
        try {
            $property = Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName $key -ErrorAction Stop
            foreach ($value in @($property.Data)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$value)) {
                    $ids.Add(([string]$value).Trim())
                }
            }
        }
        catch { }
    }
    return @($ids | Select-Object -Unique)
}

try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Stop-Recovery 'Administrator rights are required. Run Setup.exe as administrator.' 10
    }

    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    Write-Log ("Operating system: {0} (build {1})" -f $os.Caption, $os.BuildNumber)
    Write-Log ("OS architecture: {0}" -f $os.OSArchitecture)
    $cmBattSys = Join-Path $env:windir 'System32\drivers\CmBatt.sys'
    if (Test-Path -LiteralPath $cmBattSys) {
        Write-Log 'Microsoft inbox ACPI battery driver CmBatt.sys is present.'
    }
    else {
        Write-Log 'WARNING: Windows inbox CmBatt.sys was not found. The standard ACPI battery stack may need Windows component repair.'
    }

    if (-not (Get-Command Get-PnpDevice -ErrorAction SilentlyContinue)) {
        Stop-Recovery 'The Windows PnpDevice PowerShell module is unavailable; cannot safely match hardware IDs.' 13
    }
    if (-not (Test-Path -LiteralPath $IntelInf)) {
        Stop-Recovery "The bundled Intel INF is missing: $IntelInf" 30
    }

    $driverText = Get-Content -LiteralPath $IntelInf -Raw
    $hasBatteryClass = $driverText -match '(?im)^\s*Class\s*=\s*Battery\s*$'
    $hasBatteryGuid = $driverText -match '(?im)^\s*ClassGuid\s*=\s*\{72631E54-78A4-11D0-BCF7-00AA00B7B32A\}\s*$'
    if (-not $hasBatteryClass -or -not $hasBatteryGuid) {
        Stop-Recovery 'The bundled INF is not declared as a Windows Battery-class driver. Refusing installation.' 31
    }

    $expectedArchSection = if ([Environment]::Is64BitOperatingSystem) { 'NTamd64' } else { 'NTx86' }
    if ($driverText -notmatch [regex]::Escape($expectedArchSection)) {
        Stop-Recovery "The bundled Intel INF does not contain the current Windows architecture section ($expectedArchSection)." 11
    }

    $presentDevices = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    $matches = [System.Collections.Generic.List[object]]::new()
    $interesting = [System.Collections.Generic.List[object]]::new()
    foreach ($device in $presentDevices) {
        $ids = @(Get-DeviceIds -InstanceId $device.InstanceId)
        if ($device.InstanceId -match '^(?i:ACPI|I2C|PCI)\\' -or $device.Class -eq 'Battery' -or
            $device.FriendlyName -match '(?i)battery|power|pmic|fuel|gauge') {
            $interesting.Add([pscustomobject]@{
                Device = $device
                Ids = $ids
            })
        }
        foreach ($id in $ids) {
            if ($driverText.IndexOf($id, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $matches.Add([pscustomobject]@{
                    Device = $device
                    MatchedId = $id
                    AllIds = $ids
                })
                break
            }
        }
    }

    if ($interesting.Count -gt 0) {
        Write-Log 'Battery/power-related devices and their reported IDs:'
        foreach ($item in $interesting) {
            Write-Log ("  {0} | {1} | {2}" -f $item.Device.FriendlyName,$item.Device.Status,$item.Device.InstanceId)
            foreach ($id in $item.Ids) { Write-Log ("    ID: {0}" -f $id) }
        }
    }
    else {
        Write-Log 'No present ACPI/I2C/PCI battery or power-related PnP devices were found for inventory.'
    }

    if ($matches.Count -eq 0) {
        Write-Log 'No present device hardware/compatible ID matches an ID declared by IntelBatteryManagement.inf.'
        Write-Log 'The Intel driver was NOT installed. This avoids forcing a driver onto an incompatible controller.'
    }
    else {
        foreach ($match in $matches) {
            Write-Log ("Exact INF-compatible device match: {0} | {1} | {2}" -f $match.Device.FriendlyName,$match.MatchedId,$match.Device.InstanceId)
        }
        Write-Log 'Installing the signed Intel battery-management package for the matching PnP device...'
        & "$env:windir\System32\pnputil.exe" /add-driver $IntelInf /install 2>&1 |
            ForEach-Object { Write-Log ([string]$_) }
        $installExit = $LASTEXITCODE
        if ($installExit -ne 0) {
            Stop-Recovery "PnPUtil could not install the Intel battery driver. Exit code: $installExit" 32
        }
        Write-Log 'PnPUtil accepted the driver package. This confirms package staging, not battery telemetry.'
    }

    Write-Log 'Requesting Plug and Play device rescan...'
    & "$env:windir\System32\pnputil.exe" /scan-devices 2>&1 |
        ForEach-Object { Write-Log ([string]$_) }
    Start-Sleep -Seconds 4

    $after = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    $batteryNodes = @($after | Where-Object {
        $_.Class -eq 'Battery' -or $_.InstanceId -match '(?i)ACPI\\.*PNP0C0A'
    })
    foreach ($node in $batteryNodes) {
        $problemCode = 'unknown'
        try {
            $problem = Get-PnpDeviceProperty -InstanceId $node.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop
            if ($null -ne $problem.Data) { $problemCode = [string]$problem.Data }
        }
        catch { }
        Write-Log ("Battery PnP device: Name={0}; Status={1}; ProblemCode={2}; InstanceId={3}" -f $node.FriendlyName,$node.Status,$problemCode,$node.InstanceId)
    }
    if ($batteryNodes.Count -eq 0) {
        Write-Log 'No Windows Battery-class or ACPI PNP0C0A device is present after the rescan.'
    }

    $win32Batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    if ($win32Batteries.Count -gt 0) {
        foreach ($battery in $win32Batteries) {
            Write-Log ("Battery telemetry: Name={0}; Charge={1}%; Status={2}; DesignCapacity={3}; FullChargeCapacity={4}" -f $battery.Name,$battery.EstimatedChargeRemaining,$battery.BatteryStatus,$battery.DesignCapacity,$battery.FullChargeCapacity)
        }
        Write-Log 'Windows exposes battery telemetry through Win32_Battery.'
        Write-Log "Recovery log: $LogPath"
        exit 0
    }

    Write-Log 'Win32_Battery returned no telemetry. The driver package alone did not expose a working Windows battery.'
    Write-Log 'The remaining cause may be missing/broken firmware ACPI battery methods or a different unsupported controller.'
    Write-Log "Recovery log: $LogPath"
    if ($matches.Count -gt 0) { exit 40 }
    exit 41
}
catch {
    Write-Log ("Unexpected recovery error: {0}" -f $_.Exception.Message)
    Write-Log "Log: $LogPath"
    exit 99
}
 -or
        $driverText -notmatch '(?im)^\s*ClassGuid\s*=\s*\{72631E54-78A4-11D0-BCF7-00AA00B7B32A\}\s*
        Stop-Recovery 'The bundled INF is not declared as a Windows Battery-class driver. Refusing installation.' 31
    }

    $presentDevices = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    $matches = [System.Collections.Generic.List[object]]::new()
    $interesting = [System.Collections.Generic.List[object]]::new()
    foreach ($device in $presentDevices) {
        $ids = @(Get-DeviceIds -InstanceId $device.InstanceId)
        if ($device.InstanceId -match '^(?i:ACPI|I2C|PCI)\\' -or $device.Class -eq 'Battery' -or
            $device.FriendlyName -match '(?i)battery|power|pmic|fuel|gauge') {
            $interesting.Add([pscustomobject]@{
                Device = $device
                Ids = $ids
            })
        }
        foreach ($id in $ids) {
            if ($driverText.IndexOf($id, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $matches.Add([pscustomobject]@{
                    Device = $device
                    MatchedId = $id
                    AllIds = $ids
                })
                break
            }
        }
    }

    if ($interesting.Count -gt 0) {
        Write-Log 'Battery/power-related devices and their reported IDs:'
        foreach ($item in $interesting) {
            Write-Log ("  {0} | {1} | {2}" -f $item.Device.FriendlyName,$item.Device.Status,$item.Device.InstanceId)
            foreach ($id in $item.Ids) { Write-Log ("    ID: {0}" -f $id) }
        }
    }
    else {
        Write-Log 'No present ACPI/I2C/PCI battery or power-related PnP devices were found for inventory.'
    }

    if ($matches.Count -eq 0) {
        Write-Log 'No present device hardware/compatible ID matches an ID declared by IntelBatteryManagement.inf.'
        Write-Log 'The Intel driver was NOT installed. This avoids forcing a driver onto an incompatible controller.'
    }
    else {
        foreach ($match in $matches) {
            Write-Log ("Exact INF-compatible device match: {0} | {1} | {2}" -f $match.Device.FriendlyName,$match.MatchedId,$match.Device.InstanceId)
        }
        Write-Log 'Installing the signed Intel battery-management package for the matching PnP device...'
        & "$env:windir\System32\pnputil.exe" /add-driver $IntelInf /install 2>&1 |
            ForEach-Object { Write-Log ([string]$_) }
        $installExit = $LASTEXITCODE
        if ($installExit -ne 0) {
            Stop-Recovery "PnPUtil could not install the Intel battery driver. Exit code: $installExit" 32
        }
        Write-Log 'PnPUtil accepted the driver package. This confirms package staging, not battery telemetry.'
    }

    Write-Log 'Requesting Plug and Play device rescan...'
    & "$env:windir\System32\pnputil.exe" /scan-devices 2>&1 |
        ForEach-Object { Write-Log ([string]$_) }
    Start-Sleep -Seconds 4

    $after = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    $batteryNodes = @($after | Where-Object {
        $_.Class -eq 'Battery' -or $_.InstanceId -match '(?i)ACPI\\.*PNP0C0A'
    })
    foreach ($node in $batteryNodes) {
        $problemCode = 'unknown'
        try {
            $problem = Get-PnpDeviceProperty -InstanceId $node.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop
            if ($null -ne $problem.Data) { $problemCode = [string]$problem.Data }
        }
        catch { }
        Write-Log ("Battery PnP device: Name={0}; Status={1}; ProblemCode={2}; InstanceId={3}" -f $node.FriendlyName,$node.Status,$problemCode,$node.InstanceId)
    }
    if ($batteryNodes.Count -eq 0) {
        Write-Log 'No Windows Battery-class or ACPI PNP0C0A device is present after the rescan.'
    }

    $win32Batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    if ($win32Batteries.Count -gt 0) {
        foreach ($battery in $win32Batteries) {
            Write-Log ("Battery telemetry: Name={0}; Charge={1}%; Status={2}; DesignCapacity={3}; FullChargeCapacity={4}" -f $battery.Name,$battery.EstimatedChargeRemaining,$battery.BatteryStatus,$battery.DesignCapacity,$battery.FullChargeCapacity)
        }
        Write-Log 'Windows exposes battery telemetry through Win32_Battery.'
        Write-Log "Recovery log: $LogPath"
        exit 0
    }

    Write-Log 'Win32_Battery returned no telemetry. The driver package alone did not expose a working Windows battery.'
    Write-Log 'The remaining cause may be missing/broken firmware ACPI battery methods or a different unsupported controller.'
    Write-Log "Recovery log: $LogPath"
    if ($matches.Count -gt 0) { exit 40 }
    exit 41
}
catch {
    Write-Log ("Unexpected recovery error: {0}" -f $_.Exception.Message)
    Write-Log "Log: $LogPath"
    exit 99
}
) {
        Stop-Recovery 'The bundled INF is not declared as a Windows Battery-class driver. Refusing installation.' 31
    }

    $presentDevices = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    $matches = [System.Collections.Generic.List[object]]::new()
    $interesting = [System.Collections.Generic.List[object]]::new()
    foreach ($device in $presentDevices) {
        $ids = @(Get-DeviceIds -InstanceId $device.InstanceId)
        if ($device.InstanceId -match '^(?i:ACPI|I2C|PCI)\\' -or $device.Class -eq 'Battery' -or
            $device.FriendlyName -match '(?i)battery|power|pmic|fuel|gauge') {
            $interesting.Add([pscustomobject]@{
                Device = $device
                Ids = $ids
            })
        }
        foreach ($id in $ids) {
            if ($driverText.IndexOf($id, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $matches.Add([pscustomobject]@{
                    Device = $device
                    MatchedId = $id
                    AllIds = $ids
                })
                break
            }
        }
    }

    if ($interesting.Count -gt 0) {
        Write-Log 'Battery/power-related devices and their reported IDs:'
        foreach ($item in $interesting) {
            Write-Log ("  {0} | {1} | {2}" -f $item.Device.FriendlyName,$item.Device.Status,$item.Device.InstanceId)
            foreach ($id in $item.Ids) { Write-Log ("    ID: {0}" -f $id) }
        }
    }
    else {
        Write-Log 'No present ACPI/I2C/PCI battery or power-related PnP devices were found for inventory.'
    }

    if ($matches.Count -eq 0) {
        Write-Log 'No present device hardware/compatible ID matches an ID declared by IntelBatteryManagement.inf.'
        Write-Log 'The Intel driver was NOT installed. This avoids forcing a driver onto an incompatible controller.'
    }
    else {
        foreach ($match in $matches) {
            Write-Log ("Exact INF-compatible device match: {0} | {1} | {2}" -f $match.Device.FriendlyName,$match.MatchedId,$match.Device.InstanceId)
        }
        Write-Log 'Installing the signed Intel battery-management package for the matching PnP device...'
        & "$env:windir\System32\pnputil.exe" /add-driver $IntelInf /install 2>&1 |
            ForEach-Object { Write-Log ([string]$_) }
        $installExit = $LASTEXITCODE
        if ($installExit -ne 0) {
            Stop-Recovery "PnPUtil could not install the Intel battery driver. Exit code: $installExit" 32
        }
        Write-Log 'PnPUtil accepted the driver package. This confirms package staging, not battery telemetry.'
    }

    Write-Log 'Requesting Plug and Play device rescan...'
    & "$env:windir\System32\pnputil.exe" /scan-devices 2>&1 |
        ForEach-Object { Write-Log ([string]$_) }
    Start-Sleep -Seconds 4

    $after = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    $batteryNodes = @($after | Where-Object {
        $_.Class -eq 'Battery' -or $_.InstanceId -match '(?i)ACPI\\.*PNP0C0A'
    })
    foreach ($node in $batteryNodes) {
        $problemCode = 'unknown'
        try {
            $problem = Get-PnpDeviceProperty -InstanceId $node.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop
            if ($null -ne $problem.Data) { $problemCode = [string]$problem.Data }
        }
        catch { }
        Write-Log ("Battery PnP device: Name={0}; Status={1}; ProblemCode={2}; InstanceId={3}" -f $node.FriendlyName,$node.Status,$problemCode,$node.InstanceId)
    }
    if ($batteryNodes.Count -eq 0) {
        Write-Log 'No Windows Battery-class or ACPI PNP0C0A device is present after the rescan.'
    }

    $win32Batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    if ($win32Batteries.Count -gt 0) {
        foreach ($battery in $win32Batteries) {
            Write-Log ("Battery telemetry: Name={0}; Charge={1}%; Status={2}; DesignCapacity={3}; FullChargeCapacity={4}" -f $battery.Name,$battery.EstimatedChargeRemaining,$battery.BatteryStatus,$battery.DesignCapacity,$battery.FullChargeCapacity)
        }
        Write-Log 'Windows exposes battery telemetry through Win32_Battery.'
        Write-Log "Recovery log: $LogPath"
        exit 0
    }

    Write-Log 'Win32_Battery returned no telemetry. The driver package alone did not expose a working Windows battery.'
    Write-Log 'The remaining cause may be missing/broken firmware ACPI battery methods or a different unsupported controller.'
    Write-Log "Recovery log: $LogPath"
    if ($matches.Count -gt 0) { exit 40 }
    exit 41
}
catch {
    Write-Log ("Unexpected recovery error: {0}" -f $_.Exception.Message)
    Write-Log "Log: $LogPath"
    exit 99
}
