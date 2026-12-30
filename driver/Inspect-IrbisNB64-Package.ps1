param(
    [string]$OutputDirectory = 'nb64-investigation'
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path '.').Path
$out = Join-Path $root $OutputDirectory
$work = Join-Path $env:RUNNER_TEMP 'irbis-nb64'
$zip = Join-Path $work 'DRIVERS_NB64.zip'
$expanded = Join-Path $work 'expanded'
New-Item -ItemType Directory -Force -Path $work,$out | Out-Null

# The OEM HTTPS host currently presents an expired certificate. We may retrieve
# bytes from this exact official host for inspection only; no package is approved
# for installation unless its vendor-signed CAT validates and contains its INF/SYS.
$url = 'https://download.irbis.su/%23fw.cloudbooks.windows/Cloudbook%20IRBIS%20NB64/DRIVERS_NB64.zip'
Write-Warning 'The official Irbis host has an expired TLS certificate. Download uses --insecure only to retrieve the archive; driver packages are subsequently validated against their signed CAT catalogs.'
$curlArgs = @('--fail','--location','--show-error','--retry','2','--connect-timeout','30','--max-time','1800','--insecure','--output',$zip,$url)
& curl.exe @curlArgs
if ($LASTEXITCODE -ne 0) { throw "Download from official Irbis archive failed. curl exit code: $LASTEXITCODE" }
if (!(Test-Path -LiteralPath $zip) -or (Get-Item -LiteralPath $zip).Length -lt 1MB) {
    throw 'Downloaded OEM archive is missing or unexpectedly small.'
}
$archiveInfo = Get-Item -LiteralPath $zip
$sha256 = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
Write-Host ("Archive size: {0:N0} bytes; SHA256: {1}" -f $archiveInfo.Length,$sha256)
Expand-Archive -LiteralPath $zip -DestinationPath $expanded -Force

$infs = @(Get-ChildItem -LiteralPath $expanded -Filter '*.inf' -Recurse -File)
if ($infs.Count -eq 0) { throw 'The official NB64 archive contained no INF files.' }

$programFilesX86 = [Environment]::GetFolderPath('ProgramFilesX86')
$kitRoot = Join-Path $programFilesX86 'Windows Kits\10\bin'
$signToolItem = Get-ChildItem -LiteralPath $kitRoot -Filter 'signtool.exe' -Recurse -File -ErrorAction Stop |
    Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } |
    Sort-Object FullName -Descending | Select-Object -First 1
if ($null -eq $signToolItem) { throw 'Windows SDK SignTool was not found; signed driver validation is mandatory.' }
$signTool = $signToolItem.FullName

function Get-InfValue([string]$Text,[string]$Key) {
    $m = [regex]::Match($Text, "(?im)^\s*" + [regex]::Escape($Key) + "\s*=\s*([^;\r\n]+)")
    if ($m.Success) { return $m.Groups[1].Value.Trim().Trim('"') }
    return ''
}
$rows = [System.Collections.Generic.List[object]]::new()
$copyDirs = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($inf in $infs) {
    $raw = Get-Content -LiteralPath $inf.FullName -Raw
    $class = Get-InfValue $raw 'Class'
    $provider = Get-InfValue $raw 'Provider'
    $driverVer = Get-InfValue $raw 'DriverVer'
    $catalog = Get-InfValue $raw 'CatalogFile'
    $classGuid = Get-InfValue $raw 'ClassGuid'
    $idMatches = [regex]::Matches($raw,'(?im)^\s*[^;\r\n]*?((?:ACPI|PCI|USB|I2C|GPIO|ROOT|SWC|INT33|PNP)\\[A-Z0-9_&.*-]+)')
    $ids = @($idMatches | ForEach-Object { $_.Groups[1].Value.Trim() } | Sort-Object -Unique)
    $sys = @([regex]::Matches($raw,'(?i)\b[A-Za-z0-9_.-]+\.sys\b') | ForEach-Object { $_.Value } | Sort-Object -Unique)
    $relative = $inf.FullName.Substring($expanded.Length).TrimStart('\')
    $search = $inf.Name + [Environment]::NewLine + $class + [Environment]::NewLine + $provider + [Environment]::NewLine + $raw
    $relevant = $search -match '(?i)battery|fuel.?gauge|power.?management|embedded.?controller|smbus|i2c|gpio|pnp0c0a|pnp0c09|int33fe|dptf|thermal'
    $signature = 'NOT_TESTED'
    $signedCat = ''
    if ($relevant) {
        $catFiles = @(Get-ChildItem -LiteralPath $inf.DirectoryName -Filter '*.cat' -File -ErrorAction SilentlyContinue)
        foreach ($cat in $catFiles) {
            & $signTool verify /kp /q $cat.FullName *> $null
            if ($LASTEXITCODE -ne 0) { continue }
            & $signTool verify /kp /q /c $cat.FullName $inf.FullName *> $null
            if ($LASTEXITCODE -ne 0) { continue }
            $allSysValid = $true
            foreach ($sysName in $sys) {
                $sysPath = Get-ChildItem -LiteralPath $inf.DirectoryName -Filter $sysName -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($null -ne $sysPath) {
                    & $signTool verify /kp /q /c $cat.FullName $sysPath.FullName *> $null
                    if ($LASTEXITCODE -ne 0) { $allSysValid = $false; break }
                }
            }
            if ($allSysValid) {
                $signature = 'VALID_SIGNED_CATALOG_AND_INF'
                $signedCat = $cat.Name
                break
            }
        }
        if ($signature -ne 'VALID_SIGNED_CATALOG_AND_INF') { $signature = 'NO_VALID_CATALOG_MEMBERSHIP' }
        [void]$copyDirs.Add($inf.DirectoryName)
    }
    $rows.Add([pscustomobject]@{
        Inf=$relative; Class=$class; Provider=$provider; DriverVer=$driverVer
        ClassGuid=$classGuid; Catalog=$catalog; VerifiedCatalog=$signedCat
        SignatureStatus=$signature; HardwareIds=($ids -join ';')
        SysFiles=($sys -join ';'); PowerRelated=[bool]$relevant
    })
}
$rows | Sort-Object @{Expression='PowerRelated';Descending=$true},Class,Inf |
    Export-Csv -LiteralPath (Join-Path $out 'NB64-INF-inventory.csv') -NoTypeInformation -Encoding UTF8

$report = [System.Collections.Generic.List[string]]::new()
$report.Add('IRBIS NB64 OEM driver archive inspection')
$report.Add("Downloaded: $(Get-Date -Format o)")
$report.Add('Source: official download.irbis.su NB64 directory')
$report.Add('Transport note: TLS certificate expired; archive retrieved with certificate check bypass for inspection only.')
$report.Add("ArchiveBytes: $($archiveInfo.Length)")
$report.Add("ArchiveSHA256: $sha256")
$report.Add("INFCount: $($infs.Count)")
$report.Add("PowerRelatedINFCount: $(@($rows | Where-Object PowerRelated).Count)")
$report.Add("ValidSignedCandidateINFCount: $(@($rows | Where-Object { $_.PowerRelated -and $_.SignatureStatus -eq 'VALID_SIGNED_CATALOG_AND_INF' }).Count)")
$report.Add('')
$report.Add('Candidates; valid catalog means the CAT signature and INF membership passed. Exact device matching still requires hardware IDs from the target NB64.')
foreach ($r in ($rows | Where-Object PowerRelated | Sort-Object Class,Inf)) {
    $report.Add("INF: $($r.Inf)")
    $report.Add("  Class=$($r.Class); Provider=$($r.Provider); DriverVer=$($r.DriverVer)")
    $report.Add("  Signature=$($r.SignatureStatus); CAT=$($r.VerifiedCatalog)")
    $report.Add("  IDs=$($r.HardwareIds)")
    $report.Add("  SYS=$($r.SysFiles)")
}
$report | Set-Content -LiteralPath (Join-Path $out 'NB64-driver-inspection.txt') -Encoding UTF8

$candidateRoot = Join-Path $out 'candidate-packages'
New-Item -ItemType Directory -Force -Path $candidateRoot | Out-Null
$i = 0
foreach ($dir in $copyDirs) {
    $i++
    $target = Join-Path $candidateRoot ('Package{0:D3}' -f $i)
    New-Item -ItemType Directory -Force -Path $target | Out-Null
    Get-ChildItem -LiteralPath $dir -Force | Copy-Item -Destination $target -Recurse -Force
}
"CandidatePackageDirectories: $i" | Add-Content -LiteralPath (Join-Path $out 'NB64-driver-inspection.txt')
Write-Host "Inspection complete. INF files: $($infs.Count); candidates: $i"
Get-Content -LiteralPath (Join-Path $out 'NB64-driver-inspection.txt')
