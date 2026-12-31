[CmdletBinding()]
param([string]$OutputRoot = (Join-Path $PSScriptRoot '../../artifacts/reproducibility'))

$ErrorActionPreference = 'Stop'
$compare = Join-Path $PSScriptRoot 'Compare-ProtocolLabPackageBuilds.ps1'
$root = Join-Path $OutputRoot ([guid]::NewGuid().ToString('N'))
$reference = Join-Path $root 'reference'
$candidate = Join-Path $root 'candidate'

function Write-TestIndex([string]$Directory, $Row) {
    $index = @{ schemaVersion = 'protocol-lab-package-index-v1'; packageCount = 1; packages = @($Row) }
    $index | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $Directory 'package-index.json')
}

function Assert-Rejected([string]$Reason, [scriptblock]$Check) {
    try { & $Check | Out-Null }
    catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        return
    }
    throw "Expected comparison to reject '$Reason'."
}

# Build a real component twice. Only the test indexes and the byte-drift
# fixture below are synthetic. No release decision depends on this output.
foreach ($dir in $reference, $candidate) {
    & (Join-Path $PSScriptRoot 'Build-ProtocolLabComponentPackage.ps1') -OutputRoot $dir -AllowDirtySource -ComponentPath 'scenarios/raw-quic-transport' | Out-Null
    $archive = Get-ChildItem -LiteralPath $dir -File -Filter '*.plabpkg'
    $sidecar = "$($archive.FullName).build-attestation.json"
    $attestation = Get-Content -Raw -LiteralPath $sidecar | ConvertFrom-Json
    $row = @{
        artifactName = $archive.Name
        packageId = $attestation.package.packageId
        packageVersion = $attestation.package.packageVersion
        kind = 'scenario-pack'
        sizeBytes = $archive.Length
        sha256 = $attestation.package.sha256
        buildAttestation = @{
            status = 'passed'
            artifactName = "$($archive.Name).build-attestation.json"
            sha256 = (Get-FileHash -LiteralPath $sidecar).Hash.ToLowerInvariant()
            sourceCommitSha = $attestation.source.commitSha
        }
    }
    Write-TestIndex $dir $row
}

& $compare $reference $candidate
& $compare $reference $candidate -PackageId $row.packageId
Assert-Rejected 'distinct package output' { & $compare $reference $reference }
Assert-Rejected 'Missing requested package' { & $compare $reference $candidate -PackageId @($row.packageId, 'missing') }
$invalid = $row.Clone()
$invalid.artifactName = '../other.plabpkg'
Write-TestIndex $candidate $invalid
Assert-Rejected 'Unsafe or duplicate' { & $compare $reference $candidate }
$invalid = $row.Clone()
$invalid.packageVersion = '0.0.0-test'
Write-TestIndex $candidate $invalid
Assert-Rejected 'Build metadata differs' { & $compare $reference $candidate }
$invalid = $row.Clone()
$invalid.buildAttestation = $row.buildAttestation.Clone()
$invalid.buildAttestation.sha256 = '0' * 64
Write-TestIndex $candidate $invalid
Assert-Rejected 'differs from the build index' { & $compare $reference $candidate }
$invalid = $row.Clone()
$invalid.sha256 = '0' * 64
Write-TestIndex $candidate $invalid
Assert-Rejected 'differs from the build index' { & $compare $reference $candidate }

# Recompute both outer hashes around a changed payload with unchanged inputs.
$fixture = Join-Path $root 'drift'
[void][IO.Directory]::CreateDirectory($fixture)
$changed = Join-Path $fixture $archive.Name
Copy-Item -LiteralPath $archive.FullName -Destination $changed
$zip = [IO.Compression.ZipFile]::Open($changed, [IO.Compression.ZipArchiveMode]::Update)
try { [void]$zip.CreateEntry('extra.txt') } finally { $zip.Dispose() }
$row.sizeBytes = (Get-Item -LiteralPath $changed).Length
$row.sha256 = (Get-FileHash -LiteralPath $changed).Hash.ToLowerInvariant()
$attestation.package.sha256 = $row.sha256
$attestation.package.immutableIdentity = "$($row.packageId)@$($row.packageVersion)#$($row.sha256)"
$attestation | ConvertTo-Json -Depth 32 | Set-Content -LiteralPath "$changed.build-attestation.json"
$row.buildAttestation.sha256 = (Get-FileHash -LiteralPath "$changed.build-attestation.json").Hash.ToLowerInvariant()
Write-TestIndex $fixture $row
Assert-Rejected 'Different bytes.*same closure and configuration: True' { & $compare $reference $fixture }
Write-Output 'Package comparison controls passed.'
