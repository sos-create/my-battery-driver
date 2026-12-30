# Universal Battery Manager - Intel Cherry Trail / ACPI battery setup
# Install the signed Intel driver only if the exact ACPI\INT33FE hardware ID is present.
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
        Write-Log 'Microsoft inbox ACPI battery driver binary CmBatt.sys is present.'
    }
    else {
        Write-Log 'WARNING: Windows inbox CmBatt.sys was not found. The standard ACPI battery stack may need Windows component repair.'
    }

    if (-not (Get-Command Get-PnpDevice -ErrorAction SilentlyContinue)) {
        Stop-Recovery 'The Windows PnpDevice PowerShell module is unavailable; cannot safely match hardware IDs.' 13
    }

    $presentDevices = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    $intelNodes = @($presentDevices | Where-Object {
        $_.InstanceId -match '^ACPI\\(?:INT33FE|VEN_INT&DEV_33FE)(\\|$)'
    })

    if ($intelNodes.Count -gt 0) {
        Write-Log 'Intel Cherry Trail Battery Management Device (ACPI\INT33FE) detected.'
        foreach ($node in $intelNodes) {
            Write-Log ("Intel node: Name={0}; Status={1}; InstanceId={2}" -f $node.FriendlyName, $node.Status, $node.InstanceId)
        }
        if (-not (Test-Path -LiteralPath $IntelInf)) {
            Stop-Recovery "The Intel ACPI\INT33FE device is present but its signed driver package is missing: $IntelInf" 30
        }

        $driverText = Get-Content -LiteralPath $IntelInf -Raw
        if ($driverText -notmatch '(?i)ACPI\\INT33FE') {
            Stop-Recovery 'The bundled Intel INF does not declare ACPI\INT33FE. Refusing to install it.' 31
        }
        Write-Log 'Installing the Intel Battery Management Device driver for the exact matching ACPI hardware ID...'
        & "$env:windir\System32\pnputil.exe" /add-driver $IntelInf /install 2>&1 |
            ForEach-Object { Write-Log ([string]$_) }
        $installExit = $LASTEXITCODE
        if ($installExit -ne 0) {
            Stop-Recovery "PnPUtil could not install the Intel ACPI\INT33FE driver. Exit code: $installExit" 32
        }
        Write-Log 'PnPUtil accepted the signed Intel ACPI\INT33FE driver package.'
    }
    else {
        Write-Log 'ACPI\INT33FE is not present. The Intel Battery Management driver was NOT force-installed.'
        Write-Log 'This model may use a different battery controller; its exact hardware ID is required before adding another driver.'
    }

    Write-Log 'Requesting Plug and Play device rescan...'
    & "$env:windir\System32\pnputil.exe" /scan-devices 2>&1 |
        ForEach-Object { Write-Log ([string]$_) }
    Start-Sleep -Seconds 4

    $presentDevices = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    $batteryNodes = @($presentDevices | Where-Object {
        $_.InstanceId -match '^ACPI\\(?:PNP0C0A|VEN_PNP&DEV_0C0A)(\\|$)' -or $_.Class -eq 'Battery'
    })

    if ($batteryNodes.Count -gt 0) {
        foreach ($node in $batteryNodes) {
            $problemCode = 0
            try {
                $problem = Get-PnpDeviceProperty -InstanceId $node.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop
                if ($null -ne $problem.Data) { $problemCode = [int]$problem.Data }
            }
            catch { }
            Write-Log ("Battery device: Name={0}; Status={1}; ProblemCode={2}; InstanceId={3}" -f $node.FriendlyName, $node.Status, $problemCode, $node.InstanceId)
        }
    }
    else {
        Write-Log 'No present ACPI Control Method Battery (PNP0C0A) or Battery-class device was exposed after rescan.'
    }

    $win32Batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    if ($win32Batteries.Count -gt 0) {
        foreach ($battery in $win32Batteries) {
            Write-Log ("Battery telemetry: Name={0}; Charge={1}%; Status={2}; DesignCapacity={3}; FullChargeCapacity={4}" -f $battery.Name, $battery.EstimatedChargeRemaining, $battery.BatteryStatus, $battery.DesignCapacity, $battery.FullChargeCapacity)
        }
        Write-Log 'Windows now exposes at least one battery through Win32_Battery.'
    }
    else {
        Write-Log 'Win32_Battery returned no telemetry. Installing the Intel device driver alone did not expose a Windows battery; inspect firmware ACPI methods and the exact I2C fuel-gauge device.'
    }

    Write-Log "Recovery log: $LogPath"
    if ($win32Batteries.Count -gt 0) { exit 0 }
    if ($intelNodes.Count -gt 0) { exit 40 }
    exit 41
}
catch {
    Write-Log ("Unexpected recovery error: {0}" -f $_.Exception.Message)
    Write-Log "Log: $LogPath"
    exit 99
}
