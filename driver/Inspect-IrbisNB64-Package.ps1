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

$urls = @(
    'https://download.irbis.su/%23fw.cloudbooks.windows/Cloudbook%20IRBIS%20NB64/DRIVERS_NB64.zip',
    'http://download.irbis.su/%23fw.cloudbooks.windows/Cloudbook%20IRBIS%20NB64/DRIVERS_NB64.zip',
    'ftp://ftp.irbis.su/%23fw.cloudbooks.windows/Cloudbook%20IRBIS%20NB64/DRIVERS_NB64.zip'
)
$downloaded = $false
foreach ($url in $urls) {
    Write-Host "Trying official Irbis source: $url"
    $curlArgs = @('--fail','--location','--show-error','--retry','1','--connect-timeout','30','--max-time','1200','--output',$zip)
    if ($url.StartsWith('https://')) { $curlArgs += '--ssl-no-revoke' }
    $curlArgs += $url
    & curl.exe @curlArgs
    $curlExit = $LASTEXITCODE
    if ($curlExit -eq 0 -and (Test-Path -LiteralPath $zip) -and (Get-Item -LiteralPath $zip).Length -gt 1MB) {
        $downloaded = $true
        Write-Host "Download succeeded from $url"
        break
    }
    Write-Warning "Source failed (curl exit $curlExit): $url"
    Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
}
if (-not $downloaded) { throw 'All official Irbis HTTPS, HTTP and FTP download endpoints failed.' }

$archiveInfo = Get-Item -LiteralPath $zip
$sha256 = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
Write-Host ("Archive size: {0:N0} bytes; SHA256: {1}" -f $archiveInfo.Length,$sha256)
Expand-Archive -LiteralPath $zip -DestinationPath $expanded -Force

$infs = @(Get-ChildItem -LiteralPath $expanded -Filter '*.inf' -Recurse -File)
if ($infs.Count -eq 0) { throw 'The official NB64 archive contained no INF files.' }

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
    $rows.Add([pscustomobject]@{
        Inf=$relative; Class=$class; Provider=$provider; DriverVer=$driverVer
        ClassGuid=$classGuid; Catalog=$catalog
        HardwareIds=($ids -join ';'); SysFiles=($sys -join ';')
        PowerRelated=[bool]$relevant
    })
    if ($relevant) { [void]$copyDirs.Add($inf.DirectoryName) }
}
$rows | Sort-Object @{Expression='PowerRelated';Descending=$true},Class,Inf |
    Export-Csv -LiteralPath (Join-Path $out 'NB64-INF-inventory.csv') -NoTypeInformation -Encoding UTF8

$report = [System.Collections.Generic.List[string]]::new()
$report.Add('IRBIS NB64 OEM driver archive inspection')
$report.Add("Downloaded: $(Get-Date -Format o)")
$report.Add('Archive: DRIVERS_NB64.zip')
$report.Add("ArchiveBytes: $($archiveInfo.Length)")
$report.Add("ArchiveSHA256: $sha256")
$report.Add("INFCount: $($infs.Count)")
$report.Add("PowerRelatedINFCount: $(@($rows | Where-Object PowerRelated).Count)")
$report.Add('')
$report.Add('Power/platform candidates (candidate only; hardware match is not yet proven):')
foreach ($r in ($rows | Where-Object PowerRelated | Sort-Object Class,Inf)) {
    $report.Add("INF: $($r.Inf)")
    $report.Add("  Class=$($r.Class); Provider=$($r.Provider); DriverVer=$($r.DriverVer); Catalog=$($r.Catalog)")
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
Write-Host "Inspection complete. INF files: $($infs.Count); candidate package directories: $i"
Get-Content -LiteralPath (Join-Path $out 'NB64-driver-inspection.txt')
