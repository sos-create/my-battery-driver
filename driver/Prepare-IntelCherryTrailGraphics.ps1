param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Win32','x64')]
    [string]$Platform,

    [Parameter(Mandatory = $true)]
    [string]$Destination
)
$ErrorActionPreference = 'Stop'

$WorkRoot = Join-Path $env:RUNNER_TEMP ('intel-cherry-trail-' + $Platform)
$ArchivePath = Join-Path $WorkRoot 'intel-15.40.5171.zip'
$ExtractRoot = Join-Path $WorkRoot 'Extracted'
New-Item -ItemType Directory -Force -Path $WorkRoot,$Destination | Out-Null
if (Test-Path -LiteralPath $Destination) {
    Get-ChildItem -LiteralPath $Destination -Force | Remove-Item -Recurse -Force
}
if (Test-Path -LiteralPath $ExtractRoot) {
    Remove-Item -LiteralPath $ExtractRoot -Recurse -Force
}

if ($Platform -eq 'x64') {
    $Url = 'https://downloadmirror.intel.com/30196/a08/win64_15.40.5171.zip'
    $ExpectedSha256 = '27F9FDC710F256B58D8695FC5051E7E752F1A1F90AF708122DF2680234D904AD'
    $InfName = 'igdlh64.inf'
    $Architecture = 'NTamd64'
} else {
    $Url = 'https://downloadmirror.intel.com/30196/a08/win32_15.40.5171.zip'
    $ExpectedSha256 = 'CD706A454B39E14406D87903EBC6E646132137381042C15EEBB5F30E72ED9E19'
    $InfName = 'igdlh.inf'
    $Architecture = 'NTx86'
}

Write-Host "Downloading official Intel 15.40.5171 package for $Platform..."
& curl.exe --fail --location --show-error --retry 3 --connect-timeout 30 --max-time 1800 --output $ArchivePath $Url
if ($LASTEXITCODE -ne 0) { throw "Intel driver download failed: curl exit $LASTEXITCODE" }

$ActualSha256 = (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256).Hash
if ($ActualSha256 -ne $ExpectedSha256) {
    throw "Intel archive SHA256 mismatch. Expected=$ExpectedSha256 Actual=$ActualSha256"
}
Write-Host "Official Intel archive hash verified: $ActualSha256"

Expand-Archive -LiteralPath $ArchivePath -DestinationPath $ExtractRoot -Force

$programFilesX86 = [Environment]::GetFolderPath('ProgramFilesX86')
$kitRoot = Join-Path $programFilesX86 'Windows Kits\10\bin'
$signtoolItem = Get-ChildItem -LiteralPath $kitRoot -Filter 'signtool.exe' -Recurse -File |
    Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } |
    Sort-Object FullName -Descending |
    Select-Object -First 1
if ($null -eq $signtoolItem) { throw 'Windows SDK signtool.exe was not found.' }
$signtool = $signtoolItem.FullName

$candidates = @(Get-ChildItem -LiteralPath $ExtractRoot -Filter $InfName -Recurse -File)
$selected = $null
foreach ($candidate in $candidates) {
    $infText = Get-Content -LiteralPath $candidate.FullName -Raw
    if ($infText.IndexOf('PCI\VEN_8086&DEV_22B0',[StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
    $archPattern = '(?i)\b' + [regex]::Escape($Architecture) + '(?:\.\d+)*\b'
    if ($infText -notmatch $archPattern) { continue }
    $selected = $candidate
    break
}
if ($null -eq $selected) {
    throw "Intel package does not contain $InfName for $Architecture and PCI\VEN_8086&DEV_22B0."
}

$sourceDir = $selected.DirectoryName
$catalogs = @(Get-ChildItem -LiteralPath $sourceDir -Filter '*.cat' -Recurse -File)
$verifiedCatalog = $null
foreach ($catalog in $catalogs) {
    & $signtool verify /kp /q $catalog.FullName *> $null
    if ($LASTEXITCODE -ne 0) { continue }
    & $signtool verify /kp /q /c $catalog.FullName $selected.FullName *> $null
    if ($LASTEXITCODE -eq 0) {
        $verifiedCatalog = $catalog
        break
    }
}
if ($null -eq $verifiedCatalog) {
    throw 'No Microsoft-kernel-policy-valid Intel CAT catalog containing the selected INF was found.'
}

$infText = Get-Content -LiteralPath $selected.FullName -Raw
$sysNames = @([regex]::Matches($infText,'(?i)\b[A-Za-z0-9_.-]+\.sys\b') |
    ForEach-Object { $_.Value } | Sort-Object -Unique)
$packageSys = [System.Collections.Generic.List[string]]::new()
$inboxSys = [System.Collections.Generic.List[string]]::new()
foreach ($sysName in $sysNames) {
    $sysFile = Get-ChildItem -LiteralPath $sourceDir -Filter $sysName -Recurse -File |
        Select-Object -First 1
    if ($null -eq $sysFile) {
        if ($sysName -ieq 'WUDFRd.sys') {
            $inboxDriver = Join-Path $env:windir 'System32\drivers\WUDFRd.sys'
            if (Test-Path -LiteralPath $inboxDriver) {
                $inboxSys.Add($sysName)
                continue
            }
        }
        throw "Required Intel graphics SYS file is missing: $sysName"
    }

    & $signtool verify /kp /q /c $verifiedCatalog.FullName $sysFile.FullName *> $null
    if ($LASTEXITCODE -ne 0) {
        & $signtool verify /kp /q $sysFile.FullName *> $null
        if ($LASTEXITCODE -ne 0) {
            throw "Kernel driver signature check failed: $($sysFile.FullName)"
        }
    }
    $packageSys.Add($sysName)
}

$PackageFolder = Join-Path $Destination 'IntelGraphics'
New-Item -ItemType Directory -Force -Path $PackageFolder | Out-Null
# Keep the signed driver manifest plus only payload files actually named by
# the INF. The full vendor folder also contains setup/UI language resources.
$allSourceFiles = @(Get-ChildItem -LiteralPath $sourceDir -Recurse -File)
$packageFiles = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
$packageFiles.Add($selected)
$packageFiles.Add($verifiedCatalog)
foreach ($file in $allSourceFiles) {
    if ($file.FullName -eq $selected.FullName -or $file.FullName -eq $verifiedCatalog.FullName) {
        continue
    }
    if ($infText.IndexOf($file.Name,[StringComparison]::OrdinalIgnoreCase) -ge 0) {
        $packageFiles.Add($file)
    }
}
$uniqueFiles = @($packageFiles | Sort-Object FullName -Unique)
foreach ($file in $uniqueFiles) {
    $relativePath = $file.FullName.Substring($sourceDir.Length).TrimStart('\')
    $destinationPath = Join-Path $PackageFolder $relativePath
    $destinationParent = Split-Path -Parent $destinationPath
    New-Item -ItemType Directory -Force -Path $destinationParent | Out-Null
    Copy-Item -LiteralPath $file.FullName -Destination $destinationPath -Force
}

foreach ($sysName in $packageSys) {
    if (@(Get-ChildItem -LiteralPath $PackageFolder -Filter ([string]$sysName) -Recurse -File).Count -eq 0) {
        throw "Slim package is missing required SYS file after filtering: $sysName"
    }
}

$copiedInf = Join-Path $PackageFolder $InfName
$copiedCat = Join-Path $PackageFolder $verifiedCatalog.Name
if (!(Test-Path -LiteralPath $copiedInf) -or !(Test-Path -LiteralPath $copiedCat)) {
    throw 'Selected INF/CAT was not copied into the standalone driver payload.'
}

# The x5-Z8350 needs the signed Intel display miniport plus the matching
# user-mode runtimes. On x64 Windows keep both 64-bit and 32-bit DLLs so
# native and 32-bit applications retain Direct3D/OpenGL/video/OpenCL support.
$requiredRuntimeFiles = [System.Collections.Generic.List[string]]::new()
$runtimeBitness = if ($Platform -eq 'x64') { @('64','32') } else { @('32') }
foreach ($bits in $runtimeBitness) {
    foreach ($stem in @('igd10iumd','igd11dxva','igd12umd','ig9icd','igfxcmrt','igdrcl')) {
        $runtimeName = $stem + $bits + '.dll'
        $runtimeMatches = @(Get-ChildItem -LiteralPath $PackageFolder -Filter $runtimeName -Recurse -File)
        if ($runtimeMatches.Count -eq 0 -or $runtimeMatches[0].Length -le 0) {
            throw "Required Intel graphics runtime is missing from the slim package: $runtimeName"
        }
        $requiredRuntimeFiles.Add($runtimeName)
    }
}

$driverVer = [regex]::Match($infText,'(?im)^\s*DriverVer\s*=\s*([^\r\n]+)').Groups[1].Value.Trim()
if ($driverVer -notmatch '20\.19\.15\.5171') {
    throw "Unexpected Intel driver version in INF: $driverVer"
}

$manifest = [ordered]@{
    SchemaVersion = 2
    Product = 'Intel HD Graphics 400 - Cherry Trail'
    Platform = $Platform
    ArchitectureSection = $Architecture
    Version = '20.19.15.5171'
    HardwareIds = @('PCI\VEN_8086&DEV_22B0')
    Inf = ('IntelGraphics\' + $InfName)
    OriginalInf = $InfName
    Catalog = ('IntelGraphics\' + $verifiedCatalog.Name)
    DriverVer = $driverVer
    SysFiles = @($packageSys)
    RuntimeFiles = @($requiredRuntimeFiles)
    InboxSysFiles = @($inboxSys)
    SourceArchiveSha256 = $ActualSha256
    SourceUrl = $Url
}
$manifest | ConvertTo-Json -Depth 6 |
    Set-Content -LiteralPath (Join-Path $Destination 'graphics-manifest.json') -Encoding UTF8

$bytes = (Get-ChildItem -LiteralPath $Destination -Recurse -File |
    Measure-Object -Property Length -Sum).Sum
Write-Host ("Prepared signed Intel graphics package: INF={0}; CAT={1}; SYS={2}; payload={3:N1} MiB" -f
    $InfName,$verifiedCatalog.Name,($packageSys -join ','),($bytes / 1MB))
