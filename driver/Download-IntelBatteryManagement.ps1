param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Win32", "x64")]
    [string]$Platform,

    [Parameter(Mandatory = $true)]
    [string]$Destination
)
$ErrorActionPreference = 'Stop'
$arch = if ($Platform -eq 'x64') { 'x64' } else { 'x86' }
$urls = @{
    x64 = 'https://dl.driverpack.io/driverpacks/repack/Chipset/Intel/FORCED/ATOM/10x64/IntelBatteryManagement/Intel-FORCED-ATOM-10x64-IntelBatteryManagement-drp.zip'
    x86 = 'https://dl.driverpack.io/driverpacks/repack/Chipset/Intel/FORCED/ATOM/10x86/IntelBatteryManagement/Intel-FORCED-ATOM-10x86-IntelBatteryManagement-drp.zip'
}
$work = Join-Path $env:RUNNER_TEMP ("ubm-intel-battery-" + $arch)
$zip = Join-Path $work 'package.zip'
$expanded = Join-Path $work 'expanded'
New-Item -ItemType Directory -Path $work -Force | Out-Null
New-Item -ItemType Directory -Path $Destination -Force | Out-Null

Write-Host "Downloading Intel Battery Management package for $arch..."
Invoke-WebRequest -Uri $urls[$arch] -OutFile $zip -UseBasicParsing
if (!(Test-Path $zip) -or (Get-Item $zip).Length -lt 4096) {
    throw 'The downloaded Intel battery package is missing or unexpectedly small.'
}
Expand-Archive -LiteralPath $zip -DestinationPath $expanded -Force
$inf = Get-ChildItem -LiteralPath $expanded -Filter 'IntelBatteryManagement.inf' -Recurse | Select-Object -First 1
if ($null -eq $inf) { throw 'The package did not contain IntelBatteryManagement.inf.' }

$packageDir = $inf.DirectoryName
$infText = Get-Content -LiteralPath $inf.FullName -Raw
if ($infText -notmatch '(?i)ACPI\\INT33FE') { throw 'The Intel INF does not match ACPI\INT33FE; refusing to package it.' }
if ($infText -notmatch '(?i)IntelBatteryManagement\.sys') { throw 'The Intel INF does not install IntelBatteryManagement.sys.' }
$expectedSection = if ($arch -eq 'x64') { 'NTamd64' } else { 'NTx86' }
if ($infText -notmatch [regex]::Escape($expectedSection)) { throw "The Intel INF does not contain $expectedSection architecture section." }

$catMatch = [regex]::Match($infText, '(?im)^\s*CatalogFile(?:\.[^=]+)?\s*=\s*([^;\r\n]+)')
if (-not $catMatch.Success) { throw 'The Intel INF does not declare a catalog file.' }
$catName = $catMatch.Groups[1].Value.Trim().Trim('"')
$catPath = Join-Path $packageDir $catName
$sysPath = Join-Path $packageDir 'IntelBatteryManagement.sys'
if (!(Test-Path $catPath) -or !(Test-Path $sysPath)) { throw "Required Intel driver files are missing. CAT=$catPath SYS=$sysPath" }

$programFilesX86 = [Environment]::GetFolderPath('ProgramFilesX86')
$signToolRoot = Join-Path $programFilesX86 'Windows Kits\10\bin'
$signTool = Get-ChildItem -LiteralPath $signToolRoot -Filter 'signtool.exe' -Recurse |
    Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } |
    Sort-Object FullName -Descending |
    Select-Object -First 1
if ($null -eq $signTool) { throw 'Windows SDK signtool.exe was not found; cannot verify the Intel driver signature.' }

Write-Host "Verifying Intel catalog signature: $catName"
& $signTool.FullName verify /kp /v $catPath
if ($LASTEXITCODE -ne 0) { throw 'The Intel driver catalog signature is invalid or not trusted.' }

Write-Host 'Verifying that INF and SYS files belong to the signed CAT catalog...'
& $signTool.FullName verify /kp /v /c $catPath $inf.FullName
if ($LASTEXITCODE -ne 0) { throw 'The Intel INF is not validated by the signed catalog.' }
& $signTool.FullName verify /kp /v /c $catPath $sysPath
if ($LASTEXITCODE -ne 0) { throw 'The Intel SYS file is not validated by the signed catalog.' }

Get-ChildItem -LiteralPath $packageDir -Force |
    Copy-Item -Destination $Destination -Recurse -Force
if (!(Test-Path (Join-Path $Destination 'IntelBatteryManagement.inf')) -or
    !(Test-Path (Join-Path $Destination 'IntelBatteryManagement.sys')) -or
    !(Test-Path (Join-Path $Destination $catName))) {
    throw 'The verified Intel package was not copied completely.'
}
$driverVer = [regex]::Match($infText, '(?im)^\s*DriverVer\s*=\s*([^\r\n]+)').Groups[1].Value.Trim()
Write-Host "Verified and staged Intel Battery Management driver for $arch. DriverVer=$driverVer"
