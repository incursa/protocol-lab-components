[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ReferenceRoot,
    [Parameter(Mandatory)][string]$CandidateRoot,
    [ValidateNotNullOrEmpty()][string[]]$PackageId
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'PackagePaths.ps1')

function Read-ArchiveJson($Archive, [string]$Name) {
    $entry = $Archive.GetEntry($Name)
    if (!$entry -or $entry.Length -gt 1MB) { throw "Missing or oversized archive metadata '$Name'." }
    $reader = [IO.StreamReader]::new($entry.Open())
    try { return $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
}

function Read-VerifiedBuild([string]$Root) {
    $index = Get-Content -Raw -LiteralPath (Join-Path $Root 'package-index.json') | ConvertFrom-Json
    if ($index.schemaVersion -cne 'protocol-lab-package-index-v1' -or
        $index.packages -isnot [array] -or !$index.packages.Count -or $index.packages.Count -ne $index.packageCount) {
        throw "Expected a complete package index in '$Root'."
    }

    $packages = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $index.packages) {
        if ($PackageId -and $item.packageId -cnotin $PackageId) { continue }
        if ($item.packageId -isnot [string] -or $item.packageVersion -isnot [string] -or
            $item.buildAttestation.sourceCommitSha -cnotmatch '\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z') {
            throw 'Expected an indexed package ID, version and source commit.'
        }
        $name = $item.artifactName
        if ($name -isnot [string] -or $name -cnotmatch '\A[\w.+-]+\.plabpkg\z' -or !$seen.Add($name) -or
            !(Test-RelativePackagePath $name $Root) -or !(Test-RelativePackagePath "$name.build-attestation.json" $Root)) {
            throw "Unsafe or duplicate artifact name '$name'."
        }
        $path = Join-Path $Root $name
        $sidecar = "$path.build-attestation.json"
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -cne $item.sha256 -or (Get-Item -LiteralPath $path).Length -ne $item.sizeBytes -or
            $item.buildAttestation.artifactName -cne "$name.build-attestation.json" -or
            $item.buildAttestation.status -cne 'passed' -or
            (Get-FileHash -LiteralPath $sidecar -Algorithm SHA256).Hash -ne $item.buildAttestation.sha256) {
            throw "Package or attestation differs from the build index for '$name'."
        }

        $attestation = Get-Content -Raw -LiteralPath $sidecar | ConvertFrom-Json
        $zip = [IO.Compression.ZipFile]::OpenRead($path)
        try {
            Assert-PackageArchivePaths $zip
            $manifest = Read-ArchiveJson $zip 'protocol-lab-package.json'
            $provenance = Read-ArchiveJson $zip 'package-build-provenance.json'
        }
        finally { $zip.Dispose() }

        if ($attestation.schemaVersion -cne 'protocol-lab.package-build-attestation.v1' -or
            $attestation.package.sha256 -cne $hash -or
            $attestation.package.immutableIdentity -cne "$($item.packageId)@$($item.packageVersion)#$hash" -or
            $attestation.source.commitSha -cne $item.buildAttestation.sourceCommitSha -or
            $provenance.schemaVersion -cne 'protocol-lab.package-build-provenance.v2' -or
            !$provenance.build.runtimeIdentifier -or !$provenance.build.configuration -or
            $provenance.build.runtimeIdentifier -cne $attestation.build.runtimeIdentifier -or
            $provenance.build.configuration -cne $attestation.build.configuration -or
            $manifest.kind -cne $item.kind) {
            throw "Build metadata differs for '$name'."
        }
        foreach ($record in @($manifest, $attestation.package, $provenance.package)) {
            if ($record.packageId -isnot [string] -or $record.packageVersion -isnot [string] -or
                !$record.packageId -or !$record.packageVersion -or
                $record.packageId -cne $item.packageId -or $record.packageVersion -cne $item.packageVersion) {
                throw "Package identity differs for '$name'."
            }
        }
        foreach ($field in 'id', 'componentTreeDigest', 'buildRecipeDigest', 'componentClosureDigest') {
            $value = $provenance.component.$field
            if (!$value -or $value -cne $attestation.component.$field -or
                ($field -ne 'id' -and $value -cnotmatch '\A[0-9a-f]{64}\z')) {
                throw "Invalid component provenance field '$field' for '$name'."
            }
        }

        $key = "$($item.packageId)@$($item.packageVersion)/$($provenance.build.runtimeIdentifier)"
        if (!$packages.TryAdd($key, [pscustomobject]@{ Name = $name; Hash = $hash; Provenance = $provenance })) {
            throw "Duplicate package identity '$key'."
        }
    }
    foreach ($id in $PackageId) {
        if ($id -cnotin $index.packages.packageId) { throw "Missing requested package '$id' in '$Root'." }
    }
    if ($packages.Count -eq 0) { throw 'No packages selected.' }
    return $packages
}

$reference = (Resolve-Path -LiteralPath $ReferenceRoot).ProviderPath
$candidate = (Resolve-Path -LiteralPath $CandidateRoot).ProviderPath
if ($reference -eq $candidate) { throw 'Choose two distinct package output directories.' }
$first = Read-VerifiedBuild $reference
$second = Read-VerifiedBuild $candidate
$differences = [Collections.Generic.List[string]]::new()
foreach ($key in $first.Keys) {
    if (!$second.ContainsKey($key)) { $differences.Add("Missing $key"); continue }
    $a = $first[$key]
    $b = $second[$key]
    if ($a.Name -cne $b.Name) { $differences.Add("Archive name changed for $key") }
    if ($a.Hash -cne $b.Hash) {
        $sameInputs = $a.Provenance.component.componentClosureDigest -ceq $b.Provenance.component.componentClosureDigest -and
            $a.Provenance.build.configuration -ceq $b.Provenance.build.configuration
        $differences.Add("Different bytes for $key (same closure and configuration: $sameInputs). $($a.Hash) vs $($b.Hash)")
    }
}
foreach ($key in $second.Keys) {
    if (!$first.ContainsKey($key)) { $differences.Add("Unexpected $key") }
}
if ($differences.Count) { throw ($differences -join [Environment]::NewLine) }
Write-Output "Verified identical bytes for $($first.Count) indexed package variants."
