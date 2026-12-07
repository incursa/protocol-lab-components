[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$helperPath = Join-Path $PSScriptRoot 'Copy-GoThirdPartyLicenses.ps1'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) "protocol-lab-go-license-test-$([guid]::NewGuid().ToString('N'))"
$sourceRoot = Join-Path $testRoot 'source'
$quicGoRoot = Join-Path $testRoot 'modules/quic-go'
$cryptoRoot = Join-Path $testRoot 'modules/crypto'
$destination = Join-Path $testRoot 'package/third-party-licenses'
$toolchainPath = Join-Path $testRoot 'toolchain.json'

try {
    New-Item -ItemType Directory -Force -Path $sourceRoot, $quicGoRoot, $cryptoRoot | Out-Null
    Set-Content -LiteralPath (Join-Path $quicGoRoot 'LICENSE') -Value 'MIT license fixture' -Encoding utf8NoBOM
    Set-Content -LiteralPath (Join-Path $cryptoRoot 'LICENSE') -Value 'BSD license fixture' -Encoding utf8NoBOM

    $toolchain = [ordered]@{
        dependencies = @(
            [ordered]@{
                name = 'github.com/quic-go/quic-go'
                version = 'v0.60.0'
                licenseExpression = 'MIT'
                source = 'https://github.com/quic-go/quic-go/tree/v0.60.0'
            },
            [ordered]@{
                name = 'golang.org/x/crypto'
                version = 'v0.53.0'
                licenseExpression = 'BSD-3-Clause'
                source = 'https://go.googlesource.com/crypto/+/refs/tags/v0.53.0'
            }
        )
    }
    $toolchain | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $toolchainPath -Encoding utf8NoBOM

    $records = @(
        "github.com/quic-go/quic-go|v0.60.0|$quicGoRoot",
        "golang.org/x/crypto|v0.53.0|$cryptoRoot"
    )

    $discoveredDestination = Join-Path $testRoot 'package/discovered-third-party-licenses'
    $global:protocolLabGoLicenseTestInvocation = $null
    function go {
        $global:protocolLabGoLicenseTestInvocation = @($args)
        $global:LASTEXITCODE = 0
        $records | Write-Output
    }
    try {
        & $helperPath -SourceRoot $sourceRoot -Destination $discoveredDestination -ToolchainPath $toolchainPath -RuntimeIdentifier win-x64
    }
    finally {
        Remove-Item Function:\go -ErrorAction SilentlyContinue
    }
    $goInvocation = $global:protocolLabGoLicenseTestInvocation
    Remove-Variable -Name protocolLabGoLicenseTestInvocation -Scope Global -ErrorAction SilentlyContinue
    if ($null -eq $goInvocation -or $goInvocation -notcontains '-buildvcs=false') {
        throw 'Real Go dependency discovery did not disable VCS stamping.'
    }
    if ($goInvocation -notcontains 'list' -or $goInvocation -notcontains '-deps' -or
        $goInvocation[-1] -ne './cmd/quic-go-raw-load') {
        throw "Real Go dependency discovery used unexpected arguments: $($goInvocation -join ' ')"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $discoveredDestination 'index.json') -PathType Leaf)) {
        throw 'Real Go dependency discovery did not produce a license index.'
    }

    & $helperPath -SourceRoot $sourceRoot -Destination $destination -ToolchainPath $toolchainPath -RuntimeIdentifier win-x64 -DependencyRecords $records

    $indexPath = Join-Path $destination 'index.json'
    if (-not (Test-Path -LiteralPath $indexPath -PathType Leaf)) {
        throw 'License index was not generated.'
    }
    $index = Get-Content -LiteralPath $indexPath -Raw | ConvertFrom-Json
    if ($index.schemaVersion -ne 'protocol-lab.third-party-licenses.v1' -or $index.runtimeIdentifier -ne 'win-x64') {
        throw 'License index schema or runtime identifier is incorrect.'
    }
    if (@($index.modules).Count -ne 2) {
        throw 'License index must contain both resolved non-standard-library modules.'
    }
    $expectedModuleOrder = @('github.com/quic-go/quic-go', 'golang.org/x/crypto')
    if ((@($index.modules.module) -join ',') -ne ($expectedModuleOrder -join ',')) {
        throw "License index modules are not in canonical path order: $(@($index.modules.module) -join ', ')"
    }

    $permutedDestination = Join-Path $testRoot 'package/permuted-third-party-licenses'
    & $helperPath -SourceRoot $sourceRoot -Destination $permutedDestination -ToolchainPath $toolchainPath -RuntimeIdentifier win-x64 -DependencyRecords @($records[1], $records[0])
    $permutedIndexPath = Join-Path $permutedDestination 'index.json'
    $indexBytes = [IO.File]::ReadAllBytes($indexPath)
    $permutedIndexBytes = [IO.File]::ReadAllBytes($permutedIndexPath)
    if (-not [Linq.Enumerable]::SequenceEqual[byte]($indexBytes, $permutedIndexBytes)) {
        throw 'License index bytes changed when dependency discovery order changed.'
    }
    $evidenceManifest = @(
        Get-ChildItem -LiteralPath $destination -Recurse -File |
            ForEach-Object {
                $relativePath = [IO.Path]::GetRelativePath($destination, $_.FullName).Replace([IO.Path]::DirectorySeparatorChar, '/')
                "$relativePath|$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)"
            } |
            Sort-Object
    )
    $permutedEvidenceManifest = @(
        Get-ChildItem -LiteralPath $permutedDestination -Recurse -File |
            ForEach-Object {
                $relativePath = [IO.Path]::GetRelativePath($permutedDestination, $_.FullName).Replace([IO.Path]::DirectorySeparatorChar, '/')
                "$relativePath|$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)"
            } |
            Sort-Object
    )
    if (($evidenceManifest -join "`n") -cne ($permutedEvidenceManifest -join "`n")) {
        throw 'License evidence bytes changed when dependency discovery order changed.'
    }

    $releaseIntentPath = Join-Path $PSScriptRoot '../../release/release-intents/2026-12-02-quic-go-raw-load-license-evidence.json'
    $releaseIntent = Get-Content -LiteralPath $releaseIntentPath -Raw | ConvertFrom-Json
    $requiredScope = @(
        'component:quic-go-raw-load',
        'package:org.protocol-lab.components.executor.quic-go-raw-load@0.1.15',
        'evidence:go-third-party-license-index'
    )
    $requiredGates = @(
        'picoquic/native third-party-license evidence',
        'applicable licensing approval',
        'applicable release approval'
    )
    if ($releaseIntent.classification -ne 'no-release' -or
        $releaseIntent.status -ne 'pre-release' -or
        @($releaseIntent.components).Count -ne 0 -or
        @($requiredScope | Where-Object { $_ -notin @($releaseIntent.changeScope) }).Count -ne 0 -or
        @($requiredGates | Where-Object { $_ -notin @($releaseIntent.remainingGates) }).Count -ne 0) {
        throw 'The quic-go raw-load 0.1.15 candidate is not covered by its required no-release/pre-release classification and remaining gates.'
    }
    foreach ($module in @($index.modules)) {
        if ([string]::IsNullOrWhiteSpace([string]$module.licenseExpression) -or
            [string]::IsNullOrWhiteSpace([string]$module.source) -or
            [string]::IsNullOrWhiteSpace([string]$module.version)) {
            throw "License index entry for '$($module.module)' is missing provenance."
        }
        foreach ($relativeFile in @($module.licenseFiles)) {
            $licensePath = Join-Path $destination ([string]$relativeFile.Replace('/', [IO.Path]::DirectorySeparatorChar))
            if (-not (Test-Path -LiteralPath $licensePath -PathType Leaf)) {
                throw "License index entry references missing file '$relativeFile'."
            }
        }
    }

    Remove-Item -LiteralPath (Join-Path $cryptoRoot 'LICENSE') -Force
    $missingLicenseRejected = $false
    try {
        & $helperPath -SourceRoot $sourceRoot -Destination $destination -ToolchainPath $toolchainPath -RuntimeIdentifier win-x64 -DependencyRecords $records
    }
    catch {
        if ($_.Exception.Message -match 'No license or notice file was found') {
            $missingLicenseRejected = $true
        }
        else {
            throw
        }
    }
    if (-not $missingLicenseRejected) {
        throw 'A dependency without license text was not rejected.'
    }

    Write-Output 'Go third-party license packaging tests passed.'
}
finally {
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
