param(
    [string]$InputDirectory = 'nb64-investigation'
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path '.').Path
$inputRoot = Join-Path $root $InputDirectory
$candidateRoot = Join-Path $inputRoot 'candidate-packages'
$reportPath = Join-Path $inputRoot 'Windows-VM-Controller-Install-Test.txt'
if (!(Test-Path -LiteralPath $candidateRoot)) { throw "Candidate package directory missing: $candidateRoot" }

$targets = @(
    @{ Inf='Package008\intelbatterymanagement.inf'; Original='intelbatterymanagement.inf'; Role='Battery management device'; Ids=@('ACPI\INT33FE') },
    @{ Inf='Package005\iagpioe.inf'; Original='iagpioe.inf'; Role='Intel GPIO controller'; Ids=@('ACPI\INT33FF') },
    @{ Inf='Package006\iai2ce.inf'; Original='iai2ce.inf'; Role='Intel I2C host controller'; Ids=@('ACPI\808622C1') },
    @{ Inf='Package009\pmic.inf'; Original='pmic.inf'; Role='Intel PMIC'; Ids=@('ACPI\VEN_INT&DEV_33F4','ACPI\VEN_INT&DEV_33F5','ACPI\VEN_INT&DEV_33FD','ACPI\VEN_INT&DEV_34D3') },
    @{ Inf='Package001\dptf_acpi.inf'; Original='dptf_acpi.inf'; Role='Intel DPTF ACPI'; Ids=@('ACPI\INT3401','ACPI\INT3402','ACPI\INT3403','ACPI\INT3404','ACPI\INT3406','ACPI\INT3407','ACPI\INT3408','ACPI\INT3409','ACPI\INT340A','ACPI\INT340B','ACPI\INT340C','ACPI\INT343D') },
    @{ Inf='Package002\dptf_cpu.inf'; Original='dptf_cpu.inf'; Role='Intel DPTF CPU'; Ids=@('PCI\VEN_8086&DEV_22DC') },
    @{ Inf='Package003\dptf_pch.inf'; Original='dptf_pch.inf'; Role='Intel DPTF PCH'; Ids=@('PCI\VEN_8086&DEV_9CA4') },
    @{ Inf='Package004\esif_manager.inf'; Original='esif_manager.inf'; Role='Intel DPTF ESIF manager'; Ids=@('ACPI\INT3400') }
)
$lines = [System.Collections.Generic.List[string]]::new()
$lines.Add('IRBIS NB64 OEM package installation test on GitHub Windows VM')
$lines.Add("TestTime: $(Get-Date -Format o)")
$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$lines.Add("OS: $($os.Caption) $($os.Version), $($os.OSArchitecture)")
$lines.Add("VM: $($cs.Manufacturer) $($cs.Model)")
$lines.Add("CPU: $($cpu.Name)")
$lines.Add("RAM_GB: $([math]::Round($cs.TotalPhysicalMemory/1GB,2))")
$lines.Add('Install mode: PnPUtil /add-driver /install; no forced hardware binding.')
$lines.Add('')

$pnputil = Join-Path $env:windir 'System32\pnputil.exe'
$before = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
$lines.Add('Controller presence before staging:')
foreach ($t in $targets) {
    $matches = @($before | Where-Object {
        $instance = $_.InstanceId
        @($t.Ids | Where-Object { $instance -like ($_ + '*') }).Count -gt 0
    })
    $lines.Add(("{0}: {1}" -f $t.Role,$matches.Count))
    foreach ($m in $matches) { $lines.Add("  $($m.Status) | $($m.InstanceId) | $($m.FriendlyName)") }
}
$lines.Add('')

foreach ($t in $targets) {
    $inf = Join-Path $candidateRoot $t.Inf
    if (!(Test-Path -LiteralPath $inf)) { throw "Missing OEM package INF: $inf" }
    $text = Get-Content -LiteralPath $inf -Raw
    foreach ($id in $t.Ids) {
        if ($text -notmatch [regex]::Escape($id)) {
            # For DPTF packages, install if any listed compatible ID occurs.
            if ($id -eq $t.Ids[-1]) { throw "INF $($t.Original) did not declare expected compatible IDs." }
        }
    }
    $lines.Add("PACKAGE: $($t.Role) [$($t.Original)]")
    $out = & $pnputil /add-driver $inf /install 2>&1
    $exit = $LASTEXITCODE
    foreach ($line in $out) { $lines.Add("  $line") }
    $lines.Add("  ExitCode: $exit")
    if ($exit -ne 0) { throw "Windows rejected or failed to stage $($t.Original); exit code $exit" }
}
$lines.Add('')
$store = & $pnputil /enum-drivers 2>&1
$storeText = $store -join [Environment]::NewLine
$lines.Add('Driver Store verification:')
foreach ($t in $targets) {
    $present = $storeText -match [regex]::Escape($t.Original)
    $lines.Add("  $($t.Original): $present")
    if (-not $present) { throw "Windows Driver Store does not list $($t.Original) after installation." }
}
$lines.Add('')

Start-Sleep -Seconds 3
$after = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
$matchedDevices = [System.Collections.Generic.List[object]]::new()
$lines.Add('Controller binding after staging:')
foreach ($t in $targets) {
    $matches = @($after | Where-Object {
        $instance = $_.InstanceId
        @($t.Ids | Where-Object { $instance -like ($_ + '*') }).Count -gt 0
    })
    $lines.Add(("{0}: {1}" -f $t.Role,$matches.Count))
    foreach ($m in $matches) {
        $matchedDevices.Add($m)
        $infPath = ''
        $problem = ''
        $service = ''
        try { $infPath = [string](Get-PnpDeviceProperty -InstanceId $m.InstanceId -KeyName 'DEVPKEY_Device_DriverInfPath' -ErrorAction Stop).Data } catch {}
        try { $problem = [string](Get-PnpDeviceProperty -InstanceId $m.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop).Data } catch {}
        try { $service = [string](Get-PnpDeviceProperty -InstanceId $m.InstanceId -KeyName 'DEVPKEY_Device_Service' -ErrorAction Stop).Data } catch {}
        $lines.Add("  Status=$($m.Status); ProblemCode=$problem; INF=$infPath; Service=$service; InstanceId=$($m.InstanceId)")
    }
}
$batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
$lines.Add('')
$lines.Add("Win32_BatteryCount: $($batteries.Count)")
foreach ($b in $batteries) {
    $lines.Add("  Name=$($b.Name); Charge=$($b.EstimatedChargeRemaining); Status=$($b.BatteryStatus); DesignCapacity=$($b.DesignCapacity); FullChargeCapacity=$($b.FullChargeCapacity)")
}
$batteryPnp = @($after | Where-Object { $_.Class -eq 'Battery' -or $_.InstanceId -match '^ACPI\\INT33FE' })
$lines.Add("BatteryPnPCount: $($batteryPnp.Count)")
foreach ($b in $batteryPnp) { $lines.Add("  $($b.Status) | $($b.InstanceId) | $($b.FriendlyName)") }

$driverErrors = @($matchedDevices | Where-Object {
    try { (Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop).Data -ne 0 }
    catch { $true }
})
if ($matchedDevices.Count -eq 0) {
    $lines.Add('')
    $lines.Add('RESULT: OEM packages passed Windows Driver Store staging, but this Microsoft virtual machine exposes none of the NB64 battery, GPIO, I2C, PMIC or DPTF controller hardware. Device binding and live battery-controller I/O cannot be tested in this VM.')
} elseif ($driverErrors.Count -gt 0) {
    $lines.Add('')
    $lines.Add("RESULT: matching PnP nodes were found, but $($driverErrors.Count) device(s) report a PnP problem or unqueryable status. Inspect the entries above.")
    $lines | Set-Content -LiteralPath $reportPath -Encoding UTF8
    throw 'One or more matching devices report a PnP problem.'
} elseif ($batteries.Count -eq 0) {
    $lines.Add('')
    $lines.Add('RESULT: matching PnP nodes have no reported PnP problem, but Windows exposes no Win32_Battery telemetry. Controller operation is not fully proven.')
} else {
    $lines.Add('')
    $lines.Add('RESULT: at least one matching device is present without a reported PnP problem and Windows exposes battery telemetry. Physical charge/discharge behavior still requires a real NB64 load test.')
}
$lines | Set-Content -LiteralPath $reportPath -Encoding UTF8
Get-Content -LiteralPath $reportPath
