# UBM battery installer - bounded, targeted PnP work only.
# Preserves the Windows inbox ACPI battery stack and never force-binds a driver.
$ErrorActionPreference = 'Stop'
$LogRoot = Join-Path $env:ProgramData 'UniversalBatteryManager\Logs'
$LogPath = Join-Path $LogRoot 'ACPI-Battery-Recovery.log'
$IntelInf = Join-Path $PSScriptRoot 'IntelBatteryManagement\IntelBatteryManagement.inf'
$BatteryClassGuid = '{72631E54-78A4-11D0-BCF7-00AA00B7B32A}'
$IntelHardwareId = 'ACPI\INT33FE'
New-Item -ItemType Directory -Path $LogRoot -Force | Out-Null

function Write-Log {
    param([string]$Message)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
}
function Get-InstalledDriverInfo {
    param([string]$InstanceId)
    $answer = [ordered]@{ InfPath=''; Service=''; Version=''; Provider=''; Description='' }
    try {
        $enumPath = 'HKLM:\SYSTEM\CurrentControlSet\Enum\' + $InstanceId
        $enum = Get-ItemProperty -LiteralPath $enumPath -ErrorAction Stop
        $answer.Service = [string]$enum.Service
        $driverKey = [string]$enum.Driver
        if ($driverKey) {
            $classPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\' + $driverKey
            $driver = Get-ItemProperty -LiteralPath $classPath -ErrorAction Stop
            $answer.InfPath = [string]$driver.InfPath
            $answer.Version = [string]$driver.DriverVersion
            $answer.Provider = [string]$driver.ProviderName
            $answer.Description = [string]$driver.DriverDesc
        }
    }
    catch { }
    return [pscustomobject]$answer
}
function Invoke-ProcessWithTimeout {
    param(
        [string]$FilePath,
        [string]$Arguments,
        [int]$TimeoutSeconds = 45
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi
    if (-not $process.Start()) { throw ('Could not start: ' + $FilePath) }
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        try { $process.Kill() } catch { }
        try { $process.WaitForExit() } catch { }
        throw ('Timed out after ' + $TimeoutSeconds + ' seconds: ' + $FilePath + ' ' + $Arguments)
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
    if ($infText -notmatch '(?im)^\s*Class\s*=\s*Battery\s*$' -or
        $infText -notmatch '(?im)^\s*ClassGuid\s*=\s*\{72631e54-78a4-11d0-bcf7-00aa00b7b32a\}\s*$') {
        throw 'The bundled INF is not the expected Windows Battery-class driver.'
    }
    if ($infText -notmatch '(?i)ACPI\\INT33FE') {
        throw 'The bundled INF does not declare ACPI\INT33FE.'
    }
    $archSection = 'NTx86'
    if ([Environment]::Is64BitOperatingSystem) { $archSection = 'NTamd64' }
    if ($infText -notmatch [regex]::Escape($archSection)) {
        throw ('The OEM INF does not support this Windows architecture: ' + $archSection)
    }

    # Query only the battery-class devices and the one hardware ID this INF supports.
    # No full-machine PnP scan and no per-device probing loop.
    $batteryFilter = "ClassGuid = '$BatteryClassGuid'"
    $batteryNodes = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter $batteryFilter -OperationTimeoutSec 10 -ErrorAction Stop)
    Write-Log ('Battery-class PnP nodes found: ' + $batteryNodes.Count)
    foreach ($node in $batteryNodes) {
        $current = Get-InstalledDriverInfo -InstanceId ([string]$node.PNPDeviceID)
        Write-Log ('BATTERY DEVICE: Name={0}; PNP={1}; Status={2}; Problem={3}; Service={4}; INF={5}; Version={6}; Provider={7}' -f $node.Name,$node.PNPDeviceID,$node.Status,$node.ConfigManagerErrorCode,$current.Service,$current.InfPath,$current.Version,$current.Provider)
        foreach ($id in @($node.HardwareID)) { Write-Log ('  HardwareID: ' + [string]$id) }
        foreach ($id in @($node.CompatibleID)) { Write-Log ('  CompatibleID: ' + [string]$id) }
    }

    $intelFilter = "PNPDeviceID LIKE 'ACPI\INT33FE%'"
    $intelNodes = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter $intelFilter -OperationTimeoutSec 10 -ErrorAction Stop)
    $intelNodes = @($intelNodes | Where-Object { $_.PNPDeviceID -match '^ACPI\\INT33FE(\\|$)' })
    Write-Log ('Exact ACPI\INT33FE device count: ' + $intelNodes.Count)

    if ($intelNodes.Count -eq 0) {
        Write-Log 'IntelBatteryManagement.inf was NOT installed: the laptop does not currently expose ACPI\INT33FE.'
        Write-Log 'The existing Microsoft ACPI/Control Method Battery driver stack was left untouched.'
    }
    else {
        $pnputil = Join-Path $env:windir 'System32\pnputil.exe'
        if (-not (Test-Path -LiteralPath $pnputil -PathType Leaf)) { throw 'Windows pnputil.exe was not found.' }

        foreach ($node in $intelNodes) {
            $instance = [string]$node.PNPDeviceID
            $oldDriver = Get-InstalledDriverInfo -InstanceId $instance
            Write-Log ('MATCH: Name={0}; PNP={1}; Status={2}; Problem={3}; CurrentINF={4}; CurrentService={5}' -f $node.Name,$instance,$node.Status,$node.ConfigManagerErrorCode,$oldDriver.InfPath,$oldDriver.Service)

            # Preserve a rollback copy of a third-party package currently attached to this node.
            if ($oldDriver.InfPath -match '^oem\d+\.inf$') {
                $backup = Join-Path $env:ProgramData ('UniversalBatteryManager\Backup\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
                New-Item -ItemType Directory -Force -Path $backup | Out-Null
                try {
                    $exportResult = Invoke-ProcessWithTimeout -FilePath $pnputil -Arguments ('/export-driver ' + $oldDriver.InfPath + ' "' + $backup + '"') -TimeoutSeconds 20
                    Write-Log ('Previous driver export exit=' + $exportResult.ExitCode + '; ' + $exportResult.Output)
                }
                catch { Write-Log ('WARNING: previous driver backup was not completed: ' + $_.Exception.Message) }
            }

            # Let Windows rank the signed INF normally. Never use /force or delete the inbox driver.
            $installResult = Invoke-ProcessWithTimeout -FilePath $pnputil -Arguments ('/add-driver "' + $IntelInf + '" /install') -TimeoutSeconds 45
            Write-Log ('PnPUtil exit=' + $installResult.ExitCode + '; ' + $installResult.Output)
            if ($installResult.ExitCode -ne 0 -and $installResult.ExitCode -ne 3010) {
                throw ('Windows rejected or failed to stage the Intel Battery Management driver. PnPUtil exit=' + $installResult.ExitCode)
            }
        }

        Start-Sleep -Seconds 2
        foreach ($node in $intelNodes) {
            $now = Get-InstalledDriverInfo -InstanceId ([string]$node.PNPDeviceID)
            $check = Get-CimInstance -ClassName Win32_PnPEntity -Filter ("PNPDeviceID = '" + ([string]$node.PNPDeviceID).Replace("'","''") + "'") -OperationTimeoutSec 8 -ErrorAction SilentlyContinue
            $problem = 'unknown'
            if ($null -ne $check) { $problem = [string]$check.ConfigManagerErrorCode }
            $isIntelPackageBound = $false
            if ($now.InfPath -match '^oem\d+\.inf
        }
    }

    # Read battery telemetry with a bounded CIM operation.
    $batteries = @(Get-CimInstance -ClassName Win32_Battery -OperationTimeoutSec 10 -ErrorAction SilentlyContinue)
    Write-Log ('Win32_Battery telemetry records: ' + $batteries.Count)
    foreach ($battery in $batteries) {
        Write-Log ('TELEMETRY: Name={0}; Charge={1}%; Status={2}; Availability={3}; BatteryStatus={4}; DesignCapacity={5}; FullChargeCapacity={6}' -f $battery.Name,$battery.EstimatedChargeRemaining,$battery.Status,$battery.Availability,$battery.BatteryStatus,$battery.DesignCapacity,$battery.FullChargeCapacity)
    }

    $activePlan = Invoke-ProcessWithTimeout -FilePath (Join-Path $env:windir 'System32\powercfg.exe') -Arguments '/getactivescheme' -TimeoutSeconds 8
    Write-Log ('ACTIVE POWER PLAN: ' + $activePlan.Output)
    if ($batteries.Count -eq 0) {
        Write-Log 'Windows returned no Win32_Battery telemetry. An installer cannot create missing firmware ACPI _STA/_BIX/_BST methods or invent a controller protocol.'
    }
    Write-Log ('Finished. Full log: ' + $LogPath)
    exit 0
}
catch {
    Write-Log ('ERROR: ' + $_.Exception.Message)
    Write-Log ('Full log: ' + $LogPath)
    exit 1
}
) {
                $boundInf = Join-Path $env:windir ('INF\' + $now.InfPath)
                if (Test-Path -LiteralPath $boundInf -PathType Leaf) {
                    $boundText = Get-Content -LiteralPath $boundInf -Raw -ErrorAction SilentlyContinue
                    if ($boundText -match '(?i)IntelBatteryManagement\.sys' -and $boundText -match '(?i)ACPI\\INT33FE') {
                        $isIntelPackageBound = $true
                    }
                }
            }
            Write-Log ('AFTER INSTALL: PNP={0}; BoundINF={1}; IntelINFBound={2}; Service={3}; Version={4}; ProblemCode={5}' -f $node.PNPDeviceID,$now.InfPath,$isIntelPackageBound,$now.Service,$now.Version,$problem)
            if (-not $isIntelPackageBound) {
                Write-Log 'Windows did not bind the Intel Battery Management INF to this node. The existing inbox/better-ranked driver was preserved; no force override was attempted.'
            }
        }
    }

    # Read battery telemetry with a bounded CIM operation.
    $batteries = @(Get-CimInstance -ClassName Win32_Battery -OperationTimeoutSec 10 -ErrorAction SilentlyContinue)
    Write-Log ('Win32_Battery telemetry records: ' + $batteries.Count)
    foreach ($battery in $batteries) {
        Write-Log ('TELEMETRY: Name={0}; Charge={1}%; Status={2}; Availability={3}; BatteryStatus={4}; DesignCapacity={5}; FullChargeCapacity={6}' -f $battery.Name,$battery.EstimatedChargeRemaining,$battery.Status,$battery.Availability,$battery.BatteryStatus,$battery.DesignCapacity,$battery.FullChargeCapacity)
    }

    $activePlan = Invoke-ProcessWithTimeout -FilePath (Join-Path $env:windir 'System32\powercfg.exe') -Arguments '/getactivescheme' -TimeoutSeconds 8
    Write-Log ('ACTIVE POWER PLAN: ' + $activePlan.Output)
    if ($batteries.Count -eq 0) {
        Write-Log 'Windows returned no Win32_Battery telemetry. An installer cannot create missing firmware ACPI _STA/_BIX/_BST methods or invent a controller protocol.'
    }
    Write-Log ('Finished. Full log: ' + $LogPath)
    exit 0
}
catch {
    Write-Log ('ERROR: ' + $_.Exception.Message)
    Write-Log ('Full log: ' + $LogPath)
    exit 1
}
