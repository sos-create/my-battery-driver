param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Win32','x64')]
    [string]$Platform,

    [Parameter(Mandatory = $true)]
    [string]$Destination
)
$ErrorActionPreference = 'Stop'
$ArchiveUrl = 'https://download.irbis.su/%23fw.cloudbooks.windows/Cloudbook%20IRBIS%20NB64/DRIVERS_NB64.zip'
$ExpectedSha256 = 'E3A71F1E0FD3F95A24FD7B2DB26E5FB63A73F36C43CC5BFE4340CDA209263D58'
$Architecture = if ($Platform -eq 'x64') { 'NTamd64' } else { 'NTx86' }
$WorkRoot = Join-Path $env:RUNNER_TEMP ('irbis-nb64-' + $Platform)
$ArchivePath = Join-Path $WorkRoot 'DRIVERS_NB64.zip'
$ExtractRoot = Join-Path $WorkRoot 'Extracted'
New-Item -ItemType Directory -Force -Path $WorkRoot,$Destination | Out-Null
if (Test-Path $ExtractRoot) { Remove-Item -LiteralPath $ExtractRoot -Recurse -Force }
Get-ChildItem -LiteralPath $Destination -Force -ErrorAction SilentlyContinue |
    Remove-Item -Recurse -Force

Write-Host 'Downloading official Irbis NB64 OEM driver archive...'
& curl.exe --fail --location --show-error --retry 2 --connect-timeout 30 --max-time 1800 --insecure --output $ArchivePath $ArchiveUrl
if ($LASTEXITCODE -ne 0) { throw "OEM archive download failed: curl exit $LASTEXITCODE" }
$actualHash = (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256).Hash
if ($actualHash -ne $ExpectedSha256) {
    throw "OEM archive SHA256 mismatch. Expected=$ExpectedSha256 Actual=$actualHash"
}
Write-Host "OEM archive SHA256 verified: $actualHash"
Expand-Archive -LiteralPath $ArchivePath -DestinationPath $ExtractRoot -Force

$programFilesX86 = [Environment]::GetFolderPath('ProgramFilesX86')
$kitRoot = Join-Path $programFilesX86 'Windows Kits\10\bin'
$signtoolItem = Get-ChildItem -LiteralPath $kitRoot -Filter 'signtool.exe' -Recurse -File |
    Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } |
    Sort-Object FullName -Descending | Select-Object -First 1
if ($null -eq $signtoolItem) { throw 'Windows SDK signtool.exe was not found; driver signature validation is mandatory.' }
$signtool = $signtoolItem.FullName

$graphicsInf = if ($Platform -eq 'x64') { 'igdlh64.inf' } else { 'igdlh.inf' }
$targets = @(
    [pscustomobject]@{ Name='IntelBatteryManagement'; Inf='IntelBatteryManagement.inf'; Ids=@('ACPI\INT33FE'); Required=$true },
    [pscustomobject]@{ Name='IntelGraphics'; Inf=$graphicsInf; Ids=@('PCI\VEN_8086&DEV_22B0'); Required=$true },
    [pscustomobject]@{ Name='IntelGPIO'; Inf='iagpioe.inf'; Ids=@('ACPI\INT33FF'); Required=$false },
    [pscustomobject]@{ Name='IntelI2C'; Inf='iai2ce.inf'; Ids=@('ACPI\808622C1'); Required=$false },
    [pscustomobject]@{ Name='IntelPMIC'; Inf='pmic.inf'; Ids=@('ACPI\VEN_INT&DEV_33F4','ACPI\VEN_INT&DEV_33F5','ACPI\VEN_INT&DEV_33FD','ACPI\VEN_INT&DEV_34D3'); Required=$false },
    [pscustomobject]@{ Name='IntelDPTF-ACPI'; Inf='dptf_acpi.inf'; Ids=@('ACPI\INT3401','ACPI\INT3402','ACPI\INT3403','ACPI\INT3404','ACPI\INT3406','ACPI\INT3407','ACPI\INT3408','ACPI\INT3409','ACPI\INT340A','ACPI\INT340B','ACPI\INT340C','ACPI\INT343D'); Required=$false },
    [pscustomobject]@{ Name='IntelDPTF-CPU'; Inf='dptf_cpu.inf'; Ids=@('PCI\VEN_8086&DEV_22DC'); Required=$false },
    [pscustomobject]@{ Name='IntelDPTF-PCH'; Inf='dptf_pch.inf'; Ids=@('PCI\VEN_8086&DEV_9CA4'); Required=$false },
    [pscustomobject]@{ Name='IntelDPTF-ESIF'; Inf='esif_manager.inf'; Ids=@('ACPI\INT3400'); Required=$false }
)

$manifestPackages = [System.Collections.Generic.List[object]]::new()
foreach ($target in $targets) {
    $candidates = @(Get-ChildItem -LiteralPath $ExtractRoot -Filter $target.Inf -Recurse -File)
    $selected = $null
    foreach ($candidate in $candidates) {
        $raw = Get-Content -LiteralPath $candidate.FullName -Raw
        $archPattern = '(?i)\b' + [regex]::Escape($Architecture) + '(?:\.\d+)*\b'
        if ($raw -notmatch $archPattern) { continue }
        $idMatch = $false
        foreach ($id in $target.Ids) {
            if ($raw.IndexOf($id,[StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $idMatch = $true
                break
            }
        }
        if ($idMatch) { $selected = $candidate; break }
    }


    if ($null -eq $selected -and $target.Name -eq 'IntelGraphics' -and $Platform -eq 'Win32') {
        # The Irbis NB64 OEM archive has no x86 display package. Use Intel's
        # official, signed Cherry Trail-compatible Win32 ZIP, pinned by SHA256.
        $intelZipUrl = 'https://downloadmirror.intel.com/30196/a08/win32_15.40.5171.zip'
        $intelZipSha256 = 'CD706A454B39E14406D87903EBC6E646132137381042C15EEBB5F30E72ED9E19'
        $intelGraphicsRoot = Join-Path $WorkRoot 'IntelGraphics-15.40.5171-x86'
        $intelGraphicsZip = Join-Path $WorkRoot 'win32_15.40.5171.zip'
        if (Test-Path -LiteralPath $intelGraphicsRoot) {
            Remove-Item -LiteralPath $intelGraphicsRoot -Recurse -Force
        }
        New-Item -ItemType Directory -Force -Path $intelGraphicsRoot | Out-Null
        Write-Host 'Downloading official Intel 15.40.5171 x86 graphics driver for Cherry Trail...'
        & curl.exe --fail --location --show-error --retry 2 --connect-timeout 30 --max-time 900 --output $intelGraphicsZip $intelZipUrl
        if ($LASTEXITCODE -ne 0) { throw "Intel x86 graphics archive download failed: curl exit $LASTEXITCODE" }
        $intelActualSha256 = (Get-FileHash -LiteralPath $intelGraphicsZip -Algorithm SHA256).Hash
        if ($intelActualSha256 -ne $intelZipSha256) {
            throw "Intel x86 graphics archive SHA256 mismatch. Expected=$intelZipSha256 Actual=$intelActualSha256"
        }
        Expand-Archive -LiteralPath $intelGraphicsZip -DestinationPath $intelGraphicsRoot -Force
        $intelCandidates = @(Get-ChildItem -LiteralPath $intelGraphicsRoot -Filter 'igdlh.inf' -Recurse -File)
        foreach ($candidate in $intelCandidates) {
            $raw = Get-Content -LiteralPath $candidate.FullName -Raw
            if ($raw.IndexOf('PCI\VEN_8086&DEV_22B0',[StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                $raw -match '(?i)\bNTx86(?:\.\d+)*\b') {
                $selected = $candidate
                break
            }
        }
        if ($null -ne $selected) {
            Write-Host ("Using Intel-signed x86 graphics package; ZIP SHA256 verified: " + $intelActualSha256)
        }
    }

    if ($null -eq $selected) {
        $message = "No $Architecture package with expected hardware IDs: $($target.Inf)"
        if ($target.Required) { throw $message }
        Write-Warning $message
        continue
    }

    $sourceDir = $selected.DirectoryName
    $catalogs = @(Get-ChildItem -LiteralPath $sourceDir -Filter '*.cat' -Recurse -File)
    $verifiedCatalog = $null
    foreach ($catalog in $catalogs) {
        & $signtool verify /kp /q $catalog.FullName *> $null
        if ($LASTEXITCODE -ne 0) { continue }
        & $signtool verify /kp /q /c $catalog.FullName $selected.FullName *> $null
        if ($LASTEXITCODE -ne 0) { continue }

        $sysNames = @([regex]::Matches((Get-Content -LiteralPath $selected.FullName -Raw),'(?i)\b[A-Za-z0-9_.-]+\.sys\b') |
            ForEach-Object { $_.Value } | Sort-Object -Unique)
        if ($sysNames.Count -eq 0) { continue }

        $allSysVerified = $true
        if ($target.Name -eq 'IntelDPTF-ESIF') {
            # Legacy ESIF UMDF package references WUDFRd.sys from Windows.
            # Its own CAT + INF are verified above. Require the real ESIF LF
            # binary, then let Windows PnPUtil perform the final package trust
            # and hash validation before Driver Store staging.
            $esifLf = Get-ChildItem -LiteralPath $sourceDir -Filter 'esif_lf.sys' -Recurse -File |
                Select-Object -First 1
            if ($null -eq $esifLf) {
                Write-Warning 'ESIF package has no esif_lf.sys payload.'
                $allSysVerified = $false
            } else {
                $wudf = Join-Path $env:windir 'System32\drivers\WUDFRd.sys'
                if (!(Test-Path -LiteralPath $wudf -PathType Leaf)) {
                    Write-Warning 'Windows inbox WUDFRd.sys is missing; ESIF UMDF package will be skipped.'
                    $allSysVerified = $false
                } else {
                    Write-Host 'ESIF CAT and INF validated; ESIF SYS present; Windows PnPUtil will verify package payload and inbox UMDF dependency.'
                }
            }
        } else {
            foreach ($sysName in $sysNames) {
                $sysFile = Get-ChildItem -LiteralPath $sourceDir -Filter $sysName -Recurse -File |
                    Select-Object -First 1

                # WUDFRd.sys is supplied by Windows and is not in the OEM archive.
                if ($null -eq $sysFile -and $sysName -ieq 'WUDFRd.sys') {
                    $inboxDriver = Join-Path $env:windir 'System32\drivers\WUDFRd.sys'
                    if (Test-Path -LiteralPath $inboxDriver -PathType Leaf) {
                        continue
                    }
                    $allSysVerified = $false
                    break
                }

                if ($null -eq $sysFile) { $allSysVerified = $false; break }

                & $signtool verify /kp /q /c $catalog.FullName $sysFile.FullName *> $null
                if ($LASTEXITCODE -ne 0) {
                    & $signtool verify /kp /q $sysFile.FullName *> $null
                    if ($LASTEXITCODE -ne 0) {
                        $allSysVerified = $false
                        break
                    }
                    Write-Host ("Verified embedded kernel signature: " + $sysFile.Name)
                }
            }
        }
        if ($allSysVerified) { $verifiedCatalog = $catalog; break }
    }

    if ($null -eq $verifiedCatalog) {
        $message = "No valid vendor-signed CAT catalog containing $($selected.Name) and its SYS file(s) was found."
        if ($target.Required) { throw $message }
        Write-Warning ("Skipping optional package: " + $message)
        continue
    }

    $packageDest = Join-Path $Destination $target.Name
    New-Item -ItemType Directory -Force -Path $packageDest | Out-Null
    Get-ChildItem -LiteralPath $sourceDir -Force |
        Copy-Item -Destination $packageDest -Recurse -Force

    $relativeInf = Join-Path $target.Name $selected.Name
    $copiedInf = Join-Path $Destination $relativeInf
    if (!(Test-Path -LiteralPath $copiedInf)) { throw "Selected INF was not copied: $copiedInf" }

    $infText = Get-Content -LiteralPath $copiedInf -Raw
    $driverVer = [regex]::Match($infText,'(?im)^\s*DriverVer\s*=\s*([^\r\n]+)').Groups[1].Value.Trim()
    $class = [regex]::Match($infText,'(?im)^\s*Class\s*=\s*([^\r\n]+)').Groups[1].Value.Trim()
    $provider = [regex]::Match($infText,'(?im)^\s*Provider\s*=\s*([^\r\n]+)').Groups[1].Value.Trim()
    $idsInInf = @($target.Ids | Where-Object {
        $infText.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0
    })
    $sysInInf = @([regex]::Matches($infText,'(?i)\b[A-Za-z0-9_.-]+\.sys\b') |
        ForEach-Object { $_.Value } | Sort-Object -Unique)
    $packageSysFiles = @($sysInInf | Where-Object {
        Test-Path -LiteralPath (Join-Path $sourceDir $_) -PathType Leaf
    })
    $inboxSysFiles = @($sysInInf | Where-Object {
        -not (Test-Path -LiteralPath (Join-Path $sourceDir $_) -PathType Leaf)
    })

    $manifestPackages.Add([pscustomobject]@{
        Name = $target.Name
        Inf = $relativeInf
        OriginalInf = $selected.Name
        Catalog = (Join-Path $target.Name ($verifiedCatalog.FullName.Substring($sourceDir.Length).TrimStart('\')))
        DriverVer = $driverVer
        Class = $class
        Provider = $provider
        HardwareIds = $idsInInf
        SysFiles = $packageSysFiles
        InboxSysFiles = $inboxSysFiles
    })
    Write-Host ("Verified OEM package: {0} | {1} | {2}" -f $selected.Name,$driverVer,$verifiedCatalog.Name)
}

if (@($manifestPackages | Where-Object { $_.OriginalInf -ieq 'IntelBatteryManagement.inf' }).Count -ne 1) {
    throw 'The verified Intel Battery Management OEM package is missing.'
}
$manifest = [ordered]@{
    SchemaVersion = 1
    Product = 'IRBIS NB64 OEM Power Drivers'
    Platform = $Platform
    ArchitectureSection = $Architecture
    SourceArchiveSha256 = $actualHash
    Packages = @($manifestPackages)
}
$manifestPath = Join-Path $Destination 'driver-manifest.json'
$manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding UTF8
Write-Host ("Prepared {0} signed OEM driver packages for {1}." -f $manifestPackages.Count,$Platform)
exit 0
