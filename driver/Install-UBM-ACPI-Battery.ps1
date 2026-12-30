# Universal Battery Manager - ACPI battery recovery
# This does not install an unsigned third-party kernel driver. It re-stages the
# Microsoft inbox battery INF and asks Windows Plug and Play to re-enumerate
# standard ACPI Control Method Battery devices (ACPI\PNP0C0A).

$ErrorActionPreference = 'Stop'
$LogRoot = Join-Path $env:ProgramData 'UniversalBatteryManager\Logs'
$LogPath = Join-Path $LogRoot 'ACPI-Battery-Recovery.log'
New-Item -ItemType Directory -Path $LogRoot -Force | Out-Null

function Write-Log {
    param([Parameter(Mandatory = $true)][string]$Message)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    Write-Host $Message
}

function Stop-Recovery {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [Parameter(Mandatory = $true)][int]$Code
    )
    Write-Log $Message
    Write-Log "Log: $LogPath"
    exit $Code
}

try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Stop-Recovery 'Administrator rights are required. Run Setup.exe as administrator.' 10
    }

    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    Write-Log ("Operating system: {0} (build {1})" -f $os.Caption, $os.BuildNumber)

    $batteryInf = Join-Path $env:windir 'INF\cmbatt.inf'
    $cmBattSys = Join-Path $env:windir 'System32\drivers\CmBatt.sys'
    if (-not (Test-Path -LiteralPath $batteryInf)) {
        Stop-Recovery "Windows inbox battery INF is missing: $batteryInf. This is an OS component; no third-party replacement was installed." 11
    }
    if (-not (Test-Path -LiteralPath $cmBattSys)) {
        Stop-Recovery "Microsoft ACPI battery driver binary is missing: $cmBattSys. Repair Windows component files before proceeding." 12
    }

    $driverService = Get-CimInstance -ClassName Win32_SystemDriver -Filter "Name='CmBatt'" -ErrorAction SilentlyContinue
    if ($null -eq $driverService) {
        Write-Log 'CmBatt service registration was not found; the inbox files exist, but Windows driver registration may be damaged.'
    }
    else {
        Write-Log ("Microsoft ACPI battery driver service: State={0}; StartMode={1}; Path={2}" -f $driverService.State, $driverService.StartMode, $driverService.PathName)
    }

    Write-Log 'Re-staging the Windows inbox cmbatt.inf package...'
    & "$env:windir\System32\pnputil.exe" /add-driver $batteryInf /install 2>&1 |
        ForEach-Object { Write-Log ([string]$_) }
    $stageExit = $LASTEXITCODE
    if ($stageExit -ne 0) {
        Write-Log "PnPUtil returned exit code $stageExit while staging cmbatt.inf; continuing with device rescan."
    }

    Write-Log 'Requesting Plug and Play device rescan...'
    & "$env:windir\System32\pnputil.exe" /scan-devices 2>&1 |
        ForEach-Object { Write-Log ([string]$_) }
    Start-Sleep -Seconds 3

    if (-not (Get-Command Get-PnpDevice -ErrorAction SilentlyContinue)) {
        Stop-Recovery 'The Windows PnpDevice PowerShell module is unavailable. The inbox package was checked, but automatic device verification could not run.' 13
    }

    $batteries = @(Get-PnpDevice -PresentOnly -ErrorAction Stop |
        Where-Object { $_.InstanceId -match '^ACPI\\(?:PNP0C0A|VEN_PNP&DEV_0C0A)(\\|$)' })

    if ($batteries.Count -eq 0) {
        $allAcpiBatteryNodes = @(Get-PnpDevice -ErrorAction SilentlyContinue |
            Where-Object { $_.InstanceId -match '^ACPI\\(?:PNP0C0A|VEN_PNP&DEV_0C0A)(\\|$)' })
        if ($allAcpiBatteryNodes.Count -gt 0) {
            Write-Log 'An ACPI battery node exists but is not currently present/enabled:'
            foreach ($node in $allAcpiBatteryNodes) {
                Write-Log ("  {0} | {1} | {2}" -f $node.Status, $node.FriendlyName, $node.InstanceId)
            }
        }
        Stop-Recovery 'No present ACPI\PNP0C0A battery device was exposed by firmware. A Windows driver cannot create the missing ACPI device or its _BIX/_BST methods; this requires a firmware/ACPI fix or a verified controller-specific driver.' 20
    }

    $hasPnpError = $false
    foreach ($battery in $batteries) {
        $problemCode = 0
        try {
            $problemProperty = Get-PnpDeviceProperty -InstanceId $battery.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop
            if ($null -ne $problemProperty.Data) {
                $problemCode = [int]$problemProperty.Data
            }
        }
        catch {
            Write-Log ("Could not read PnP problem code for {0}: {1}" -f $battery.InstanceId, $_.Exception.Message)
        }

        Write-Log ("ACPI battery found: Name={0}; Status={1}; ProblemCode={2}; InstanceId={3}" -f $battery.FriendlyName, $battery.Status, $problemCode, $battery.InstanceId)

        if ($problemCode -ne 0) {
            $hasPnpError = $true
            if ((Get-Command Disable-PnpDevice -ErrorAction SilentlyContinue) -and
                (Get-Command Enable-PnpDevice -ErrorAction SilentlyContinue)) {
                Write-Log 'Restarting the ACPI battery PnP node to rebind the inbox driver...'
                Disable-PnpDevice -InstanceId $battery.InstanceId -Confirm:$false -ErrorAction Stop
                Start-Sleep -Seconds 2
                Enable-PnpDevice -InstanceId $battery.InstanceId -Confirm:$false -ErrorAction Stop
            }
        }
    }

    if ($hasPnpError) {
        Start-Sleep -Seconds 3
        & "$env:windir\System32\pnputil.exe" /scan-devices 2>&1 |
            ForEach-Object { Write-Log ([string]$_) }
        $batteries = @(Get-PnpDevice -PresentOnly -ErrorAction Stop |
            Where-Object { $_.InstanceId -match '^ACPI\\(?:PNP0C0A|VEN_PNP&DEV_0C0A)(\\|$)' })
    }

    $win32Batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    if ($win32Batteries.Count -gt 0) {
        foreach ($battery in $win32Batteries) {
            Write-Log ("Windows battery telemetry: Name={0}; Charge={1}%; Status={2}; DesignCapacity={3}; FullChargeCapacity={4}" -f $battery.Name, $battery.EstimatedChargeRemaining, $battery.BatteryStatus, $battery.DesignCapacity, $battery.FullChargeCapacity)
        }
    }
    else {
        Write-Log 'PnP ACPI battery node exists, but Win32_Battery did not return telemetry. Firmware battery methods may be incomplete or failing.'
    }

    $remainingErrors = @()
    foreach ($battery in $batteries) {
        try {
            $problemProperty = Get-PnpDeviceProperty -InstanceId $battery.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop
            if ($null -ne $problemProperty.Data -and [int]$problemProperty.Data -ne 0) {
                $remainingErrors += ("{0}: problem code {1}" -f $battery.InstanceId, $problemProperty.Data)
            }
        }
        catch { }
    }

    if ($remainingErrors.Count -gt 0) {
        Stop-Recovery ("The ACPI battery device remains in error after re-enumeration: " + ($remainingErrors -join '; ')) 21
    }

    Write-Log 'ACPI battery device is present and has no reported PnP problem. Windows is using its inbox battery driver stack.'
    Write-Log "Recovery log: $LogPath"
    exit 0
}
catch {
    Write-Log ("Unexpected recovery error: {0}" -f $_.Exception.Message)
    Write-Log "Log: $LogPath"
    exit 99
}
