# Universal Battery Manager - safe Intel ACPI battery-device installer.
# Installs the signed Intel package only when a present device ID is declared by its INF.
$ErrorActionPreference = 'Stop'
$LogRoot = Join-Path $env:ProgramData 'UniversalBatteryManager\Logs'
$LogPath = Join-Path $LogRoot 'ACPI-Battery-Recovery.log'
$IntelInf = Join-Path $PSScriptRoot 'IntelBatteryManagement\IntelBatteryManagement.inf'
New-Item -ItemType Directory -Path $LogRoot -Force | Out-Null

function Write-Log {
    param([string]$Message)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    Write-Host $Message
}

function Stop-Recovery {
    param([string]$Message, [int]$Code)
    Write-Log $Message
    Write-Log ('Log: ' + $LogPath)
    exit $Code
}

function Get-DeviceIds {
    param([string]$InstanceId)
    $result = @()
    foreach ($key in @('DEVPKEY_Device_HardwareIds', 'DEVPKEY_Device_CompatibleIds')) {
        try {
            $p = Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName $key -ErrorAction Stop
            $result += @($p.Data | ForEach-Object { [string]$_ })
        }
        catch { }
    }
    return @($result | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
}

try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Stop-Recovery -Message 'Administrator rights are required.' -Code 10
    }

    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    Write-Log ('OS: {0}; build {1}; architecture {2}' -f $os.Caption, $os.BuildNumber, $os.OSArchitecture)

    if (-not (Get-Command Get-PnpDevice -ErrorAction SilentlyContinue)) {
        Stop-Recovery -Message 'Get-PnpDevice is unavailable; safe hardware matching cannot continue.' -Code 13
    }
    if (-not (Test-Path -LiteralPath $IntelInf -PathType Leaf)) {
        Stop-Recovery -Message ('Intel driver INF is missing: ' + $IntelInf) -Code 30
    }

    $driverText = Get-Content -LiteralPath $IntelInf -Raw
    $hasBatteryClass = $driverText -match '(?im)^\s*Class\s*=\s*Battery\s*$'
    $hasBatteryGuid = $driverText -match '(?im)^\s*ClassGuid\s*=\s*\{72631E54-78A4-11D0-BCF7-00AA00B7B32A\}\s*$'
    if (-not $hasBatteryClass -or -not $hasBatteryGuid) {
        Stop-Recovery -Message 'The INF is not a Windows Battery-class driver. Installation refused.' -Code 31
    }

    $expectedArch = 'NTx86'
    if ([Environment]::Is64BitOperatingSystem) { $expectedArch = 'NTamd64' }
    if ($driverText -notmatch [regex]::Escape($expectedArch)) {
        Stop-Recovery -Message ('INF does not support this Windows architecture: ' + $expectedArch) -Code 11
    }

    $present = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    $matches = @()
    foreach ($device in $present) {
        $ids = @(Get-DeviceIds -InstanceId $device.InstanceId)
        foreach ($id in $ids) {
            if ($driverText.IndexOf($id, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $matches += [pscustomobject]@{
                    Name = $device.FriendlyName
                    InstanceId = $device.InstanceId
                    Status = $device.Status
                    MatchedId = $id
                }
                break
            }
        }
    }

    if ($matches.Count -eq 0) {
        Write-Log 'No present device Hardware ID or Compatible ID matches the Intel INF.'
        Write-Log 'Driver installation skipped. No force-binding was attempted.'
    }
    else {
        foreach ($m in $matches) {
            Write-Log ('Matched device: {0}; {1}; ID={2}; Status={3}' -f $m.Name, $m.InstanceId, $m.MatchedId, $m.Status)
        }
        $pnputil = Join-Path $env:windir 'System32\pnputil.exe'
        $output = & $pnputil /add-driver $IntelInf /install 2>&1
        $installExit = $LASTEXITCODE
        foreach ($line in $output) { Write-Log ([string]$line) }
        if ($installExit -ne 0 -and $installExit -ne 3010) {
            Stop-Recovery -Message ('PnPUtil failed with exit code ' + $installExit) -Code 32
        }
        Write-Log 'Windows accepted the signed driver package. This alone does not prove battery telemetry.'
    }

    $pnputil = Join-Path $env:windir 'System32\pnputil.exe'
    $scanOutput = & $pnputil /scan-devices 2>&1
    foreach ($line in $scanOutput) { Write-Log ([string]$line) }
    Start-Sleep -Seconds 3

    $batteryDevices = @(Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object { $_.Class -eq 'Battery' })
    foreach ($device in $batteryDevices) {
        $problem = 'unknown'
        try {
            $p = Get-PnpDeviceProperty -InstanceId $device.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop
            $problem = [string]$p.Data
        }
        catch { }
        Write-Log ('Battery PnP: {0}; Status={1}; ProblemCode={2}; InstanceId={3}' -f $device.FriendlyName, $device.Status, $problem, $device.InstanceId)
    }

    $batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    foreach ($battery in $batteries) {
        Write-Log ('Battery telemetry: {0}; Charge={1}%; Status={2}' -f $battery.Name, $battery.EstimatedChargeRemaining, $battery.BatteryStatus)
    }

    if ($batteries.Count -gt 0) {
        Write-Log 'Windows exposes battery telemetry.'
        exit 0
    }

    Write-Log 'Windows exposes no Win32_Battery telemetry. Firmware ACPI methods or another controller may be required.'
    if ($matches.Count -gt 0) { exit 40 }
    exit 41
}
catch {
    Write-Log ('Unexpected error: ' + $_.Exception.Message)
    Write-Log ('Log: ' + $LogPath)
    exit 99
}
