[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$IndexPath,
    [Parameter(Mandatory)][string]$OutputRoot
)

$ErrorActionPreference = 'Stop'
$project = Join-Path $PSScriptRoot 'New-ProtocolLabPlatformViews.ps1'
$verify = Join-Path $PSScriptRoot 'Test-ProtocolLabPackageBuildAttestation.ps1'
$source = (Get-Item -LiteralPath $IndexPath).Directory.FullName
$index = Get-Content -LiteralPath $IndexPath -Raw | ConvertFrom-Json

function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
    try { & $Action }
    catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        return
    }
    throw "Expected rejection matching '$Reason'."
}

function Test-View([string]$Root, [string]$Platform, $Rows) {
    $path = Join-Path $Root "$Platform/package-index.json"
    $view = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    $expected = @($Rows | Where-Object {
        @($_.runtimeIdentifiers -replace '^windows-', 'win-') -ccontains $Platform
    })
    if ($view.schemaVersion -cne 'protocol-lab-platform-view-v1' -or $view.platform -cne $Platform -or
        $view.sourceCommitSha -cne $index.repository.commit -or $view.packageCount -ne $expected.Count -or
        $view.packages -isnot [array] -or $view.packages.Count -ne $expected.Count) {
        throw "Incorrect $Platform inventory."
    }
    $seen = @{}
    foreach ($row in $view.packages) {
        $key = "$($row.packageId)@$($row.packageVersion)"
        $match = @($expected | Where-Object artifactName -CEQ $row.artifactName)
        if ($seen.ContainsKey($key) -or $match.Count -ne 1 -or $row.runtimeIdentifiers -cnotcontains $Platform -or
            $row.sha256 -cne $match[0].sha256 -or $row.buildAttestation.sha256 -cne $match[0].buildAttestation.sha256 -or
            $row.buildAttestation.artifactName -cne $match[0].buildAttestation.artifactName) {
            throw "Incorrect selection for '$key' on '$Platform'."
        }
        $seen[$key] = $true
    }
    Write-Host "Checked $($seen.Count) distinct $Platform coordinates."
}

function Test-ViewChecksums([string]$Root) {
    $checkFile = Join-Path $Root 'SHA256SUMS.txt'
    $expected = foreach ($platform in 'linux-x64', 'win-x64') {
        $name = "$platform/package-index.json"
        $bytes = [IO.File]::ReadAllBytes((Get-Item -LiteralPath (Join-Path $Root $name)).FullName)
        $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        "$digest  $name"
    }
    $actual = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes((Get-Item -LiteralPath $checkFile).FullName))
    if ($actual -cne (($expected -join "`n") + "`n")) { throw 'Platform view checksums differ.' }
}

& $project -IndexPath $IndexPath -OutputRoot $OutputRoot
Test-ViewChecksums $OutputRoot
foreach ($platform in 'linux-x64', 'win-x64') { Test-View $OutputRoot $platform $index.packages }
Assert-Rejected { & $project $IndexPath $OutputRoot } 'must not already exist'

# Exercise relocated inputs and negative cases on small copies. Keep build
# artifacts, the original index and the published view directory read-only.
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ([IO.Path]::GetRandomFileName())
$inputRoot = Join-Path $testRoot 'input'
$inputIndex = Join-Path $inputRoot 'package-index.json'
$failedOutput = Join-Path $testRoot 'rejected'
$shared = $index.packages | Where-Object { @($_.runtimeIdentifiers).Count -eq 2 } | Sort-Object sizeBytes | Select-Object -First 1
$pair = $index.packages | Group-Object packageId,packageVersion | Where-Object Count -EQ 2 |
    Sort-Object { ($_.Group | Measure-Object sizeBytes -Sum).Sum } | Select-Object -First 1
if (!$shared -or !$pair) { throw 'Tests require a shared package and a platform-specific pair.' }
$rows = @($shared) + @($pair.Group)

function Write-FixtureIndex($Packages) {
    [ordered]@{
        schemaVersion = $index.schemaVersion
        repository = @{ commit = $index.repository.commit }
        packageCount = $Packages.Count
        packages = $Packages
    } | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $inputIndex
}

function Test-Rejection([string]$Reason) {
    Assert-Rejected { & $project $inputIndex $failedOutput } $Reason
    if (Test-Path -LiteralPath $failedOutput) { throw 'A rejected input left a partial platform view.' }
}

New-Item -ItemType Directory -Path $inputRoot -Force | Out-Null
try {
    foreach ($row in $rows) {
        foreach ($leaf in $row.artifactName, $row.buildAttestation.artifactName) {
            Copy-Item -LiteralPath (Join-Path $source $leaf) -Destination $inputRoot
        }
    }
    Write-FixtureIndex $rows
    & $project $inputIndex (Join-Path $testRoot 'first')
    [array]::Reverse($rows)
    Write-FixtureIndex $rows
    & $project $inputIndex (Join-Path $testRoot 'second')
    foreach ($platform in 'linux-x64', 'win-x64') {
        $first = Join-Path $testRoot "first/$platform/package-index.json"
        $second = Join-Path $testRoot "second/$platform/package-index.json"
        if ((Get-FileHash $first).Hash -cne (Get-FileHash $second).Hash) { throw 'Input order changed view bytes.' }
    }

    Test-ViewChecksums (Join-Path $testRoot 'first')
    Test-ViewChecksums (Join-Path $testRoot 'second')
    [IO.File]::AppendAllText((Join-Path $testRoot 'second/win-x64/package-index.json'), ' ')
    Assert-Rejected { Test-ViewChecksums (Join-Path $testRoot 'second') } 'Platform view checksums differ'

    $native = Join-Path $inputRoot $shared.artifactName
    $record = "$native.build-attestation.json"
    $pin = $shared.buildAttestation.sha256
    Assert-Rejected { & $verify $native $record } 'materialization path'
    Assert-Rejected { & $verify $native $record -ExpectedAttestationSha256 ('0' * 64) } 'Attestation SHA-256'
    $renamed = Join-Path $testRoot 'renamed.plabpkg'
    Copy-Item -LiteralPath $native -Destination $renamed
    Copy-Item -LiteralPath $record -Destination "$renamed.build-attestation.json"
    Assert-Rejected { & $verify $renamed $record -ExpectedAttestationSha256 $pin } 'leaf name'
    Assert-Rejected { & $verify $native "$renamed.build-attestation.json" -ExpectedAttestationSha256 $pin } 'leaf name'

    Write-FixtureIndex @($shared)
    Test-Rejection 'missing from the index'
    foreach ($fault in 'unsafe', 'missing', 'platform', 'digest', 'version') {
        $bad = $shared.PSObject.Copy()
        $reason = switch ($fault) {
            'unsafe' { $bad.artifactName = '../escape.plabpkg'; 'safe adjacent' }
            'missing' { $bad.runtimeIdentifiers = @(); 'Platform count mismatch' }
            'platform' { $bad.runtimeIdentifiers = @('win-x64', 'windows-x64'); 'Platform mismatch' }
            'digest' { $bad.sha256 = '0' * 64; 'Index and build attestation disagree' }
            'version' { $bad.packageVersion = 'different'; 'Index and build attestation disagree' }
        }
        Write-FixtureIndex @($bad)
        Test-Rejection $reason
    }

    $original = Get-Content -LiteralPath $record -Raw
    foreach ($fault in 'slashes', 'dirty', 'version', 'identity') {
        $proof = $original | ConvertFrom-Json
        $reason = switch ($fault) {
            'slashes' {
                $proof.package.materializationPath = "build\$($shared.artifactName)"
                $proof.package.buildAttestationPath = "build\$($shared.buildAttestation.artifactName)"
            }
            'dirty' { $proof.source.workingTreeClean = $false; 'clean, parity-eligible' }
            'version' {
                $proof.package.packageVersion = 'different'
                $proof.package.immutableIdentity = "$($shared.packageId)@different#$($shared.sha256)"
                'Native package identity'
            }
            'identity' { $proof.package.immutableIdentity = 'wrong'; 'Invalid immutable' }
        }
        $proof | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $record
        $testPin = (Get-FileHash -LiteralPath $record).Hash
        if ($reason) { Assert-Rejected { & $verify $native $record -ExpectedAttestationSha256 $testPin } $reason }
        else { & $verify $native $record -ExpectedAttestationSha256 $testPin }
    }
    Copy-Item -LiteralPath (Join-Path $source $shared.buildAttestation.artifactName) -Destination $record -Force

    # Two individually valid records must not compete for a coordinate.
    $alias = $shared | ConvertTo-Json -Depth 12 | ConvertFrom-Json
    $alias.artifactName = 'second.plabpkg'
    $alias.buildAttestation.artifactName = 'second.plabpkg.build-attestation.json'
    $proof = $original | ConvertFrom-Json
    $proof.package.materializationPath = 'build/second.plabpkg'
    $proof.package.buildAttestationPath = 'build/second.plabpkg.build-attestation.json'
    $other = Join-Path $inputRoot $alias.artifactName
    Copy-Item -LiteralPath $native -Destination $other
    $proof | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath "$other.build-attestation.json"
    $alias.buildAttestation.sha256 = (Get-FileHash "$other.build-attestation.json").Hash.ToLowerInvariant()
    Write-FixtureIndex @($shared, $alias)
    Test-Rejection 'Duplicate coordinate'
    [IO.File]::AppendAllText($native, 'changed')
    Assert-Rejected { & $verify $native $record -ExpectedAttestationSha256 $pin } 'Package SHA-256'
}
finally {
    Remove-Item -LiteralPath $testRoot -Recurse -Force
}
Write-Host 'Verified deterministic platform views, relocated attestations and rejection cases.'
