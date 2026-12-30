# UBM battery installer: targeted PnP queries with hard time limits.
# Keeps the Windows inbox ACPI battery stack and never force-binds a driver.
$ErrorActionPreference = 'Stop'
$LogRoot = Join-Path $env:ProgramData 'UniversalBatteryManager\Logs'
$LogPath = Join-Path $LogRoot 'ACPI-Battery-Recovery.log'
$IntelInf = Join-Path $PSScriptRoot 'IntelBatteryManagement\IntelBatteryManagement.inf'
$BatteryClassGuid = '{72631E54-78A4-11D0-BCF7-00AA00B7B32A}'
New-Item -ItemType Directory -Path $LogRoot -Force | Out-Null

function Write-Log {
    param([string]$Message)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
}
function Get-InstalledDriverInfo {
    param([string]$InstanceId)
    $info = [pscustomobject]@{
        InfPath = ''
        Service = ''
        Version = ''
        Provider = ''
        Description = ''
    }
    try {
        $enumPath = 'HKLM:\SYSTEM\CurrentControlSet\Enum\' + $InstanceId
        $enumKey = Get-ItemProperty -LiteralPath $enumPath -ErrorAction Stop
        $info.Service = [string]$enumKey.Service
        $driverKey = [string]$enumKey.Driver
        if ($driverKey) {
            $classPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\' + $driverKey
            $classKey = Get-ItemProperty -LiteralPath $classPath -ErrorAction Stop
            $info.InfPath = [string]$classKey.InfPath
            $info.Version = [string]$classKey.DriverVersion
            $info.Provider = [string]$classKey.ProviderName
            $info.Description = [string]$classKey.DriverDesc
        }
    }
    catch { }
    return $info
}
function Invoke-ProcessWithTimeout {
    param(
        [string]$FilePath,
        [string]$Arguments,
        [int]$TimeoutSeconds = 30
    )
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FilePath
    $startInfo.Arguments = $Arguments
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    if (-not $process.Start()) {
        throw ('Could not start process: ' + $FilePath)
    }

    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        try { $process.Kill() } catch { }
        try { $process.WaitForExit() } catch { }
        throw ('Process timed out after ' + $TimeoutSeconds + ' seconds: ' + $FilePath)
    }
    $process.WaitForExit()
    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $stderr = $stderrTask.GetAwaiter().GetResult()

    return [pscustomobject]@{
        ExitCode = $process.ExitCode
        Output = ($stdout + [Environment]::NewLine + $stderr).Trim()
    }
}

try {
    Remove-Item -LiteralPath $LogPath -Force -ErrorAction SilentlyContinue
    Write-Log 'UBM battery installation started.'
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Administrator rights are required.'
    }

    $os = Get-CimInstance -ClassName Win32_OperatingSystem -OperationTimeoutSec 8 -ErrorAction Stop
    Write-Log ('OS={0}; Version={1}; Build={2}; Architecture={3}' -f $os.Caption,$os.Version,$os.BuildNumber,$os.OSArchitecture)

    if (-not (Test-Path -LiteralPath $IntelInf -PathType Leaf)) {
        throw ('Intel OEM INF is missing: ' + $IntelInf)
    }
    $infText = Get-Content -LiteralPath $IntelInf -Raw
    $classOK = $infText -match '(?im)^\s*Class\s*=\s*Battery\s*$'
    $guidOK = $infText -match '(?im)^\s*ClassGuid\s*=\s*\{72631e54-78a4-11d0-bcf7-00aa00b7b32a\}\s*$'
    $idOK = $infText -match '(?i)ACPI\\INT33FE'
    if (-not $classOK -or -not $guidOK -or -not $idOK) {
        throw 'The packaged INF is not the expected Intel Battery class driver for ACPI\INT33FE.'
    }

    $archSection = 'NTx86'
    if ([Environment]::Is64BitOperatingSystem) { $archSection = 'NTamd64' }
    if ($infText -notmatch [regex]::Escape($archSection)) {
        throw ('The OEM INF does not support this Windows architecture: ' + $archSection)
    }

    # Target only the battery class, then the exact device ID from the OEM INF.
    # This avoids scanning every device and querying every PnP property.
    $batteryFilter = "ClassGuid = '$BatteryClassGuid'"
    $batteryNodes = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter $batteryFilter -OperationTimeoutSec 10 -ErrorAction Stop)
    Write-Log ('Battery-class PnP nodes found: ' + $batteryNodes.Count)
    foreach ($node in $batteryNodes) {
        $driver = Get-InstalledDriverInfo -InstanceId ([string]$node.PNPDeviceID)
        Write-Log ('BATTERY: Name={0}; PNP={1}; Status={2}; Problem={3}; Service={4}; INF={5}; Version={6}; Provider={7}' -f $node.Name,$node.PNPDeviceID,$node.Status,$node.ConfigManagerErrorCode,$driver.Service,$driver.InfPath,$driver.Version,$driver.Provider)
        foreach ($hwid in @($node.HardwareID)) {
            Write-Log ('  HardwareID=' + [string]$hwid)
        }
        foreach ($compatId in @($node.CompatibleID)) {
            Write-Log ('  CompatibleID=' + [string]$compatId)
        }
    }

    $acpiBatteryNodes = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter "PNPDeviceID LIKE 'ACPI\\PNP0C0A%'" -OperationTimeoutSec 10 -ErrorAction Stop)
    Write-Log ('Standard ACPI Control Method Battery (ACPI\PNP0C0A) devices found: ' + $acpiBatteryNodes.Count)
    foreach ($node in $acpiBatteryNodes) {
        $driver = Get-InstalledDriverInfo -InstanceId ([string]$node.PNPDeviceID)
        Write-Log ('ACPI BATTERY: Name={0}; PNP={1}; Status={2}; Problem={3}; Service={4}; INF={5}; Version={6}; Provider={7}' -f $node.Name,$node.PNPDeviceID,$node.Status,$node.ConfigManagerErrorCode,$driver.Service,$driver.InfPath,$driver.Version,$driver.Provider)
        foreach ($hwid in @($node.HardwareID)) { Write-Log ('  HardwareID=' + [string]$hwid) }
        foreach ($compatId in @($node.CompatibleID)) { Write-Log ('  CompatibleID=' + [string]$compatId) }
    }

    $intelNodes = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter "PNPDeviceID LIKE 'ACPI\\INT33FE%'" -OperationTimeoutSec 10 -ErrorAction Stop)
    $intelNodes = @($intelNodes | Where-Object { $_.PNPDeviceID -match '^ACPI\\INT33FE(\\|$)' })
    Write-Log ('Exact ACPI\INT33FE devices found: ' + $intelNodes.Count)

    if ($intelNodes.Count -eq 0) {
        Write-Log 'IntelBatteryManagement.inf was not installed because ACPI\INT33FE is not present.'
        Write-Log 'Existing Microsoft ACPI and Control Method Battery drivers were left untouched.'
    }
    else {
        $pnputil = Join-Path $env:windir 'System32\pnputil.exe'
        if (-not (Test-Path -LiteralPath $pnputil -PathType Leaf)) {
            throw 'Windows pnputil.exe was not found.'
        }

        foreach ($node in $intelNodes) {
            $instanceId = [string]$node.PNPDeviceID
            $previous = Get-InstalledDriverInfo -InstanceId $instanceId
            Write-Log ('MATCH: Name={0}; PNP={1}; Status={2}; Problem={3}; CurrentINF={4}; Service={5}' -f $node.Name,$instanceId,$node.Status,$node.ConfigManagerErrorCode,$previous.InfPath,$previous.Service)

            # Save the current third-party package for rollback, when one exists.
            if ($previous.InfPath -match '^oem\d+\.inf$') {
                $backupDir = Join-Path $env:ProgramData ('UniversalBatteryManager\Backup\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
                New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
                try {
                    $backupResult = Invoke-ProcessWithTimeout -FilePath $pnputil -Arguments ('/export-driver ' + $previous.InfPath + ' "' + $backupDir + '"') -TimeoutSeconds 15
                    Write-Log ('Previous driver export: Exit=' + $backupResult.ExitCode + '; ' + $backupResult.Output)
                }
                catch {
                    Write-Log ('WARNING: previous driver backup failed: ' + $_.Exception.Message)
                }
            }

            # Windows chooses the best-ranked signed driver. /force is deliberately not used.
            $installResult = Invoke-ProcessWithTimeout -FilePath $pnputil -Arguments ('/add-driver "' + $IntelInf + '" /install') -TimeoutSeconds 30
            Write-Log ('PnPUtil: Exit=' + $installResult.ExitCode + '; ' + $installResult.Output)
            if ($installResult.ExitCode -ne 0 -and $installResult.ExitCode -ne 3010) {
                throw ('PnPUtil failed with exit code ' + $installResult.ExitCode)
            }
        }

        Start-Sleep -Seconds 2
        foreach ($node in $intelNodes) {
            $instanceId = [string]$node.PNPDeviceID
            $current = Get-InstalledDriverInfo -InstanceId $instanceId
            $escapedInstanceId = $instanceId.Replace('\','\\').Replace("'","\'")
            $currentDevice = Get-CimInstance -ClassName Win32_PnPEntity -Filter ("PNPDeviceID = '" + $escapedInstanceId + "'") -OperationTimeoutSec 8 -ErrorAction SilentlyContinue
            $problemCode = 'unknown'
            if ($null -ne $currentDevice) {
                $problemCode = [string]$currentDevice.ConfigManagerErrorCode
            }

            $intelInfBound = $false
            if ($current.InfPath -match '^oem\d+\.inf$') {
                $boundInfPath = Join-Path $env:windir ('INF\' + $current.InfPath)
                if (Test-Path -LiteralPath $boundInfPath -PathType Leaf) {
                    $boundText = Get-Content -LiteralPath $boundInfPath -Raw -ErrorAction SilentlyContinue
                    if ($boundText -match '(?i)IntelBatteryManagement\.sys' -and $boundText -match '(?i)ACPI\\INT33FE') {
                        $intelInfBound = $true
                    }
                }
            }

            Write-Log ('AFTER INSTALL: PNP={0}; BoundINF={1}; IntelINFBound={2}; Service={3}; Version={4}; ProblemCode={5}' -f $instanceId,$current.InfPath,$intelInfBound,$current.Service,$current.Version,$problemCode)
            if (-not $intelInfBound) {
                Write-Log 'Windows kept another driver or did not bind the Intel INF. The existing inbox/better-ranked driver was preserved; no forced override was attempted.'
            }
        }
    }

    $batteries = @(Get-CimInstance -ClassName Win32_Battery -OperationTimeoutSec 10 -ErrorAction SilentlyContinue)
    Write-Log ('Win32_Battery telemetry records: ' + $batteries.Count)
    foreach ($battery in $batteries) {
        Write-Log ('TELEMETRY: Name={0}; Charge={1}%; Status={2}; BatteryStatus={3}; DesignCapacity={4}; FullChargeCapacity={5}' -f $battery.Name,$battery.EstimatedChargeRemaining,$battery.Status,$battery.BatteryStatus,$battery.DesignCapacity,$battery.FullChargeCapacity)
    }

    $powercfg = Join-Path $env:windir 'System32\powercfg.exe'
    $activePlan = Invoke-ProcessWithTimeout -FilePath $powercfg -Arguments '/getactivescheme' -TimeoutSeconds 8
    Write-Log ('ACTIVE POWER PLAN: ' + $activePlan.Output)
    if ($batteries.Count -eq 0) {
        Write-Log 'Windows returned no Win32_Battery telemetry. Firmware ACPI methods may be absent or a different controller may be used.'
    }
    Write-Log ('Finished. Full log: ' + $LogPath)
    exit 0
}
catch {
    Write-Log ('ERROR: ' + $_.Exception.Message)
    Write-Log ('Full log: ' + $LogPath)
    exit 1
}
