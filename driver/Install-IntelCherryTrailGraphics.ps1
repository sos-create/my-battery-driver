param(
    [Parameter(Mandatory = $true)]
    [string]$PackageRoot,
    [switch]$ValidateOnly,
    [switch]$NoUi
)
$ErrorActionPreference = 'Stop'
$LogRoot = Join-Path $env:ProgramData 'IrbisNB64Graphics\Logs'
$LogPath = Join-Path $LogRoot 'Intel-Graphics-Installation.log'
New-Item -ItemType Directory -Force -Path $LogRoot | Out-Null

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
        # Leave disabled services disabled; never stop a service that is running.
        if ($service.StartMode -notin @('Auto','Automatic')) {
            Write-Log ("OPTIONAL SERVICE UNCHANGED: {0}; StartMode={1}; State={2}" -f $ServiceName,$service.StartMode,$service.State)
            return
        }
        Set-Service -Name $ServiceName -StartupType Manual -ErrorAction Stop
        $after = Get-CimInstance -ClassName Win32_Service -Filter ("Name='" + $filterName + "'") -ErrorAction SilentlyContinue
        if ($null -ne $after) {
            Write-Log ("OPTIONAL SERVICE SET TO MANUAL: {0}; StartMode={1}; State={2}" -f $ServiceName,$after.StartMode,$after.State)
        }
    }
    catch {
        Write-Log ("OPTIONAL SERVICE WARNING: {0}; {1}" -f $ServiceName,$_.Exception.Message)
    }
}

function Write-DisplayDiagnostics {
    Write-Log 'DISPLAY DIAGNOSTICS: checking active adapter, mode and brightness interfaces.'
    try {
        $adapters = @(Get-CimInstance -ClassName Win32_VideoController -OperationTimeoutSec 15 -ErrorAction Stop)
        foreach ($adapter in $adapters) {
            $mode = '{0}x{1}@{2}Hz' -f $adapter.CurrentHorizontalResolution,
                $adapter.CurrentVerticalResolution,$adapter.CurrentRefreshRate
            Write-Log ("DISPLAY MODE: Adapter={0}; Mode={1}; Driver={2}" -f
                $adapter.Name,$mode,$adapter.DriverVersion)
        }
    } catch {
        Write-Log ('DISPLAY MODE WARNING: ' + $_.Exception.Message)
    }

    try {
        $gpuDevices = @(Get-CimInstance -ClassName Win32_PnPEntity -OperationTimeoutSec 20 -ErrorAction Stop |
            Where-Object {
                ([string]$_.DeviceID).StartsWith('PCI\VEN_8086&DEV_22B0',[StringComparison]::OrdinalIgnoreCase)
            })
        foreach ($device in $gpuDevices) {
            Write-Log ("GPU DEVICE STATUS: Name={0}; ConfigManagerErrorCode={1}; Status={2}" -f
                $device.Name,$device.ConfigManagerErrorCode,$device.Status)
        }
    } catch {
        Write-Log ('GPU DEVICE STATUS WARNING: ' + $_.Exception.Message)
    }

    try {
        $brightness = @(Get-CimInstance -Namespace 'root/WMI' -ClassName 'WmiMonitorBrightness' -ErrorAction Stop)
        if ($brightness.Count -eq 0) {
            Write-Log 'BRIGHTNESS INTERFACE: WmiMonitorBrightness is not exposed. The display driver is installed, but panel brightness also depends on the laptop firmware/ACPI interface; a reboot may be required.'
        } else {
            foreach ($monitor in $brightness) {
                Write-Log ("BRIGHTNESS INTERFACE: Available; Current={0}%; SupportedLevels={1}" -f
                    $monitor.CurrentBrightness,(@($monitor.Levels) -join ','))
            }
        }
    } catch {
        Write-Log ('BRIGHTNESS INTERFACE WARNING: root/WMI query failed: ' + $_.Exception.Message)
    }

    try {
        $brightnessMethods = @(Get-CimInstance -Namespace 'root/WMI' -ClassName 'WmiMonitorBrightnessMethods' -ErrorAction Stop)
        if ($brightnessMethods.Count -gt 0) {
            Write-Log ("BRIGHTNESS CONTROL METHODS: Available for {0} monitor(s)." -f $brightnessMethods.Count)
        } else {
            Write-Log 'BRIGHTNESS CONTROL METHODS: No WmiMonitorBrightnessMethods instance is exposed.'
        }
    } catch {
        Write-Log ('BRIGHTNESS CONTROL METHODS WARNING: ' + $_.Exception.Message)
    }
    Write-Log 'DISPLAY DIAGNOSTICS: complete; diagnostics do not change user display settings.'
}

function Invoke-Native {
    param([string]$FilePath,[string[]]$Arguments,[int]$TimeoutSeconds = 120)
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FilePath
    $startInfo.Arguments = ($Arguments | ForEach-Object {
        if ($_ -match '\s') { '"' + $_.Replace('"','\"') + '"' } else { $_ }
    }) -join ' '
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    if (-not $process.Start()) { throw "Could not start: $FilePath" }
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        try { $process.Kill() } catch {}
        throw "Timed out: $FilePath"
    }
    $process.WaitForExit()
    [pscustomobject]@{
        ExitCode = $process.ExitCode
        Output = (($stdout.GetAwaiter().GetResult()) + [Environment]::NewLine +
                  ($stderr.GetAwaiter().GetResult())).Trim()
    }
}

try {
    Remove-Item -LiteralPath $LogPath -Force -ErrorAction SilentlyContinue
    Write-Log 'Intel Cherry Trail graphics driver installation started.'
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $ValidateOnly -and
        -not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Administrator rights are required.'
    }

    $manifestPath = Join-Path $PackageRoot 'graphics-manifest.json'
    if (!(Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "Graphics manifest is missing: $manifestPath"
    }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($manifest.SchemaVersion -ne 2 -or $manifest.Version -ne '20.19.15.5171') {
        throw 'Unsupported or unexpected Intel graphics package manifest.'
    }
    if ($manifest.HardwareIds -notcontains 'PCI\VEN_8086&DEV_22B0') {
        throw 'Manifest does not target the Intel Cherry Trail graphics device.'
    }
    if (-not $ValidateOnly) {
        if ([Environment]::Is64BitOperatingSystem -and $manifest.Platform -ne 'x64') {
            throw 'The Win32 graphics package cannot be installed on 64-bit Windows.'
        }
        if (-not [Environment]::Is64BitOperatingSystem -and $manifest.Platform -ne 'Win32') {
            throw 'The x64 graphics package cannot be installed on 32-bit Windows.'
        }
    }

    $infPath = Join-Path $PackageRoot ([string]$manifest.Inf)
    $catPath = Join-Path $PackageRoot ([string]$manifest.Catalog)
    if (!(Test-Path -LiteralPath $infPath -PathType Leaf) -or
        !(Test-Path -LiteralPath $catPath -PathType Leaf)) {
        throw 'The Intel graphics INF/CAT package is incomplete.'
    }
    $infText = Get-Content -LiteralPath $infPath -Raw
    if ($infText.IndexOf('PCI\VEN_8086&DEV_22B0',[StringComparison]::OrdinalIgnoreCase) -lt 0) {
        throw 'The selected Intel INF does not contain the x5-Z8350 graphics hardware ID.'
    }
    foreach ($sysName in @($manifest.SysFiles)) {
        if (@(Get-ChildItem -LiteralPath (Split-Path -Parent $infPath) -Filter ([string]$sysName) -Recurse -File).Count -eq 0) {
            throw "Required Intel SYS payload is missing: $sysName"
        }
    }
    if (@($manifest.RuntimeFiles).Count -lt 6) {
        throw 'Graphics manifest is missing the required Direct3D/OpenGL/video/OpenCL runtime list.'
    }
    $graphicsRoot = Split-Path -Parent $infPath
    foreach ($runtimeName in @($manifest.RuntimeFiles)) {
        if ([string]::IsNullOrWhiteSpace([string]$runtimeName) -or
            $infText.IndexOf([string]$runtimeName,[StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw "Runtime manifest entry is not referenced by the signed Intel INF: $runtimeName"
        }
        $runtimePath = @(Get-ChildItem -LiteralPath $graphicsRoot -Filter ([string]$runtimeName) -Recurse -File)
        if ($runtimePath.Count -eq 0 -or $runtimePath[0].Length -le 0) {
            throw "Required Intel user-mode graphics runtime is missing: $runtimeName"
        }
        Write-Log ("RUNTIME CHECK: {0}; Size={1:N0} bytes" -f $runtimeName,$runtimePath[0].Length)
    }

    foreach ($sysName in @($manifest.InboxSysFiles)) {
        if ([string]$sysName -ine 'WUDFRd.sys') {
            throw "Unexpected Windows inbox driver dependency: $sysName"
        }
        if (!(Test-Path -LiteralPath (Join-Path $env:windir 'System32\drivers\WUDFRd.sys'))) {
            throw 'Windows inbox WUDFRd.sys is missing.'
        }
    }

    $signature = Get-AuthenticodeSignature -LiteralPath $catPath
    if ($signature.Status -ne 'Valid') {
        throw "Intel CAT catalog signature is not valid: $($signature.Status)"
    }
    Write-Log ("PACKAGE CHECK: Version={0}; INF={1}; CAT={2}; Signature={3}" -f
        $manifest.Version,$manifest.Inf,$manifest.Catalog,$signature.Status)

    if ($ValidateOnly) {
        Write-Log 'Validation-only mode: no graphics driver was installed.'
        exit 0
    }

    $video = @(Get-CimInstance -ClassName Win32_VideoController -OperationTimeoutSec 15 -ErrorAction SilentlyContinue)
    foreach ($adapter in $video) {
        Write-Log ("CURRENT DISPLAY: Name={0}; Version={1}; PNP={2}" -f
            $adapter.Name,$adapter.DriverVersion,$adapter.PNPDeviceID)
    }

    $targetDevice = @($video | Where-Object {
        ([string]$_.PNPDeviceID).StartsWith('PCI\VEN_8086&DEV_22B0',[StringComparison]::OrdinalIgnoreCase)
    })
    if ($targetDevice.Count -eq 0) {
        throw 'Intel GPU PCI\VEN_8086&DEV_22B0 was not found among present display adapters. No existing driver was removed or changed. Check Device Manager > Display adapters > Hardware IDs.'
    }

    $pnputil = Join-Path $env:windir 'System32\pnputil.exe'
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        $native = Join-Path (Join-Path $env:windir 'Sysnative') 'pnputil.exe'
        if (Test-Path -LiteralPath $native) { $pnputil = $native }
    }
    if (!(Test-Path -LiteralPath $pnputil)) { throw 'Windows pnputil.exe was not found.' }

    $result = Invoke-Native -FilePath $pnputil -Arguments @('/add-driver',$infPath,'/install') -TimeoutSeconds 180
    Write-Log ("PNPUTIL: Exit={0}; {1}" -f $result.ExitCode,$result.Output)
    if ($result.ExitCode -ne 0) { throw "Windows rejected the Intel graphics package (PnPUtil exit $($result.ExitCode))." }

    Start-Sleep -Seconds 3
    $signed = @(Get-CimInstance -ClassName Win32_PnPSignedDriver -OperationTimeoutSec 20 -ErrorAction SilentlyContinue |
        Where-Object {
            ([string]$_.DeviceID).StartsWith('PCI\VEN_8086&DEV_22B0',[StringComparison]::OrdinalIgnoreCase)
        })
    $intelBound = @($signed | Where-Object {
        $_.DriverProviderName -match 'Intel' -and
        ([version]$_.DriverVersion -ge [version]'20.19.15.5171')
    })

    foreach ($entry in $signed) {
        Write-Log ("BOUND DISPLAY DRIVER: Provider={0}; Version={1}; INF={2}; Device={3}" -f
            $entry.DriverProviderName,$entry.DriverVersion,$entry.InfName,$entry.DeviceID)
    }
    if ($intelBound.Count -eq 0) {
        throw 'The INF was accepted into Windows, but Intel 20.19.15.5171 (or newer Intel driver) is not bound to the GPU. The old driver was not removed; inspect Device Manager and the installation log.'
    }

    # Avoid unnecessary always-on Intel UI/HDCP helpers on the small Atom platform.
    # Kernel display, Direct3D/OpenGL and video driver components remain installed.
    Set-OptionalServiceManual -ServiceName 'igfxCUIService2.0.0.0'
    Set-OptionalServiceManual -ServiceName 'cphs'

    $store = Invoke-Native -FilePath $pnputil -Arguments @('/enum-drivers') -TimeoutSeconds 45
    if ($store.ExitCode -ne 0 -or $store.Output -notmatch [regex]::Escape([string]$manifest.OriginalInf)) {
        throw 'Intel driver binding was reported, but Driver Store verification failed. Local package files are being kept.'
    }

    Write-DisplayDiagnostics

    try {
        $bytes = (Get-ChildItem -LiteralPath $PackageRoot -Recurse -File |
            Measure-Object -Property Length -Sum).Sum
        Remove-Item -LiteralPath $PackageRoot -Recurse -Force
        Write-Log ("TEMPORARY PACKAGE CACHE REMOVED: {0:N1} MiB; Intel driver remains in Windows Driver Store." -f ($bytes / 1MB))
    } catch {
        Write-Log ("CACHE CLEANUP WARNING: installed driver is retained; local package copy remains: " + $_.Exception.Message)
    }

    Write-Log 'SUCCESS: Intel graphics driver 20.19.15.5171 (or newer Intel version) is bound to the Cherry Trail GPU.'
    exit 0
}
catch {
    Write-Log ('INSTALLATION ERROR: ' + $_.Exception.Message)
    Write-Log ('Full log: ' + $LogPath)
    if (-not $NoUi -and -not $ValidateOnly) {
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            [System.Windows.Forms.MessageBox]::Show(
                $_.Exception.Message + [Environment]::NewLine + [Environment]::NewLine + "Log: $LogPath",
                'Intel Graphics for IRBIS NB64',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        } catch {}
    }
    exit 1
}
