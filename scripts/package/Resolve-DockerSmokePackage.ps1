[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Root,
    [Parameter(Mandatory)][string]$PackageRoot,
    [Parameter(Mandatory)][string]$ComponentPath
)

$ErrorActionPreference = 'Stop'
$component = Join-Path $Root $ComponentPath
$expected = Get-Content -LiteralPath (Join-Path $component 'protocol-lab-package.json') -Raw | ConvertFrom-Json
# Both smoke scripts run the Windows executors on the host and use unsuffixed Docker targets.
$suffix = if ($expected.kind -ceq 'test-executor') { '.win-x64' } else { '' }
$name = "$($expected.packageId).$($expected.packageVersion)$suffix.plabpkg"
$path = Join-Path $PackageRoot $name
if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing smoke package: $name" }

function Read-ArchiveJson([string]$EntryName) {
    $entries = @($zip.Entries | Where-Object FullName -CEQ $EntryName)
    if ($entries.Count -ne 1) { throw "$name must contain exactly one $EntryName." }
    $reader = [IO.StreamReader]::new($entries[0].Open())
    try { $reader.ReadToEnd() | ConvertFrom-Json }
    finally { $reader.Dispose() }
}

$zip = [IO.Compression.ZipFile]::OpenRead($path)
try {
    $actual = Read-ArchiveJson 'protocol-lab-package.json'
    if ($actual.schemaVersion -cne 'protocol-lab-package-v2' -or $actual.kind -cne $expected.kind -or
        $actual.packageId -cne $expected.packageId -or $actual.packageVersion -cne $expected.packageVersion) {
        throw "Smoke package identity mismatch: $name"
    }
    if ($expected.kind -ceq 'test-executor') {
        $binary = "bin/win-x64/$(Split-Path $ComponentPath -Leaf).exe"
        if (-not $zip.GetEntry($binary)) { throw "$name is missing $binary." }
    }
    if ($ComponentPath -ceq 'executors/go-tls13-executor') {
        # The TLS executor builder pins the load generator to the executor package version.
        $generator = (Read-ArchiveJson 'toolchain.json').loadGenerator
        if ($generator.id -cne 'go-crypto-tls13-load' -or $generator.version -cne $expected.packageVersion) {
            throw "Smoke load generator mismatch: $name"
        }
    }
    if ($expected.kind -ceq 'scenario-pack') {
        $authority = Get-Content -LiteralPath (Join-Path $component 'authority-lock.json') -Raw | ConvertFrom-Json
        if (-not $authority.commit -or (Read-ArchiveJson 'authority-lock.json').commit -cne $authority.commit) {
            throw "Smoke scenario authority mismatch: $name"
        }
    }
}
finally { $zip.Dispose() }

Get-Item -LiteralPath $path
