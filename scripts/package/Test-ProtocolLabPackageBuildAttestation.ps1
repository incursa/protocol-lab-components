[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PackagePath,
    [Parameter(Mandatory)][string]$AttestationPath,
    [switch]$RequireParityEligible,
    [string]$ExpectedAttestationSha256,
    [switch]$PassThru
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $PackagePath -PathType Leaf)) {
    throw "Package artifact not found: $PackagePath"
}

if (-not (Test-Path -LiteralPath $AttestationPath -PathType Leaf)) {
    throw "Package build attestation not found: $AttestationPath"
}

$pinned = $PSBoundParameters.ContainsKey('ExpectedAttestationSha256')
if ($pinned) {
    # A trusted index pins the original sidecar. Never rebase its recorded paths.
    $bytes = [IO.File]::ReadAllBytes((Get-Item -LiteralPath $AttestationPath).FullName)
    if ($ExpectedAttestationSha256 -notmatch '\A[0-9a-fA-F]{64}\z' -or
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ne $ExpectedAttestationSha256) {
        throw 'Attestation SHA-256 does not match the expected digest.'
    }
    $attestation = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xfeff) | ConvertFrom-Json
}
else {
    $attestation = Get-Content -LiteralPath $AttestationPath -Raw | ConvertFrom-Json
}
if ($attestation.schemaVersion -ne 'protocol-lab.package-build-attestation.v1') {
    throw "Unsupported package build attestation schema '$($attestation.schemaVersion)'."
}

$requiredValues = [ordered]@{
    'source.repository' = [string]$attestation.source.repository
    'source.commitSha' = [string]$attestation.source.commitSha
    'source.dirtyState' = [string]$attestation.source.dirtyState
    'build.configuration' = [string]$attestation.build.configuration
    'build.runtimeIdentifier' = [string]$attestation.build.runtimeIdentifier
    'package.packageId' = [string]$attestation.package.packageId
    'package.packageVersion' = [string]$attestation.package.packageVersion
    'package.sha256' = [string]$attestation.package.sha256
    'package.materializationPath' = [string]$attestation.package.materializationPath
}

foreach ($entry in $requiredValues.GetEnumerator()) {
    if ([string]::IsNullOrWhiteSpace($entry.Value)) {
        throw "Package build attestation is missing required value '$($entry.Key)'."
    }
}

if ([string]$attestation.source.commitSha -notmatch '^[0-9a-fA-F]{40,64}$') {
    throw "Package source commit SHA is malformed."
}

if ($attestation.package.sha256 -isnot [string] -or $attestation.package.sha256 -notmatch '\A[0-9a-fA-F]{64}\z') {
    throw "Package SHA-256 is malformed."
}

$actualPackagePath = [System.IO.Path]::GetFullPath((Resolve-Path -LiteralPath $PackagePath).Path)
if ($pinned) {
    $name = (Get-Item -LiteralPath $actualPackagePath).Name
    $recordedName = ([string]$attestation.package.materializationPath -split '[\\/]')[-1]
    $recordedSidecar = ([string]$attestation.package.buildAttestationPath -split '[\\/]')[-1]
    if ($name -cne $recordedName -or $recordedSidecar -cne "$name.build-attestation.json" -or
        (Get-Item -LiteralPath $AttestationPath).Name -cne $recordedSidecar) {
        throw 'Package or attestation leaf name differs from the pinned build.'
    }
    $package = $attestation.package
    if ($package.immutableIdentity -cne "$($package.packageId)@$($package.packageVersion)#$($package.sha256)") {
        throw 'Invalid immutable package identity.'
    }
    if ($attestation.parityEligible -isnot [bool] -or !$attestation.parityEligible -or
        $attestation.source.workingTreeClean -isnot [bool] -or !$attestation.source.workingTreeClean -or
        $attestation.source.dirtyState -cne 'clean') {
        throw 'A relocated package requires a clean, parity-eligible build.'
    }
}
else {
    $recordedPackagePath = [System.IO.Path]::GetFullPath([string]$attestation.package.materializationPath)
    if (-not [string]::Equals($actualPackagePath, $recordedPackagePath, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Package materialization path does not match the attestation."
    }
}

$actualHash = (Get-FileHash -LiteralPath $actualPackagePath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actualHash -ne ([string]$attestation.package.sha256).ToLowerInvariant()) {
    throw "Package SHA-256 does not match the build attestation."
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
. (Join-Path $PSScriptRoot "PackagePaths.ps1")
$archive = [System.IO.Compression.ZipFile]::OpenRead($actualPackagePath)
try {
    Assert-PackageArchivePaths $archive
    if ($pinned) {
        $reader = [IO.StreamReader]::new($archive.GetEntry('protocol-lab-package.json').Open())
        try { $public = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
        if ($public.packageId -cne $package.packageId -or $public.packageVersion -cne $package.packageVersion) {
            throw 'Native package identity differs from its attestation.'
        }
    }
    $entry = $archive.Entries | Where-Object FullName -eq 'package-build-provenance.json' | Select-Object -First 1
    if ($null -eq $entry) {
        throw 'Package does not contain package-build-provenance.json.'
    }

    $reader = [System.IO.StreamReader]::new($entry.Open())
    try { $embedded = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
    if ($embedded.schemaVersion -eq 'protocol-lab.package-build-provenance.v1') {
        if ([string]$embedded.source.repository -ne [string]$attestation.source.repository -or
            [string]$embedded.source.commitSha -ne [string]$attestation.source.commitSha -or
            [string]$embedded.source.dirtyState -ne [string]$attestation.source.dirtyState -or
            [string]$embedded.build.configuration -ne [string]$attestation.build.configuration -or
            [string]$embedded.build.runtimeIdentifier -ne [string]$attestation.build.runtimeIdentifier -or
            [string]$embedded.package.packageId -cne [string]$attestation.package.packageId -or
            [string]$embedded.package.packageVersion -cne [string]$attestation.package.packageVersion) {
            throw 'Embedded package build provenance does not match the external build attestation.'
        }
    }
    elseif ($embedded.schemaVersion -eq 'protocol-lab.package-build-provenance.v2') {
        foreach ($field in @('id', 'componentTreeDigest', 'buildRecipeDigest', 'componentClosureDigest')) {
            if ([string]::IsNullOrWhiteSpace([string]$embedded.component.$field) -or
                [string]$embedded.component.$field -ne [string]$attestation.component.$field) {
                throw "Embedded component closure provenance '$field' does not match the external build attestation."
            }
        }
        if ([string]$embedded.build.configuration -ne [string]$attestation.build.configuration -or
            [string]$embedded.build.runtimeIdentifier -ne [string]$attestation.build.runtimeIdentifier -or
            [string]$embedded.package.packageId -cne [string]$attestation.package.packageId -or
            [string]$embedded.package.packageVersion -cne [string]$attestation.package.packageVersion) {
            throw 'Embedded component package identity does not match the external build attestation.'
        }
    }
    else {
        throw "Unsupported embedded package build provenance schema '$($embedded.schemaVersion)'."
    }

    $internalManifestEntry = $archive.Entries |
        Where-Object FullName -eq 'protocol-lab.internal.json' |
        Select-Object -First 1
    if ($null -ne $internalManifestEntry) {
        $internalReader = [System.IO.StreamReader]::new($internalManifestEntry.Open())
        try { $internalManifest = $internalReader.ReadToEnd() | ConvertFrom-Json } finally { $internalReader.Dispose() }

        if (-not ($internalManifest.environments -is [System.Array])) {
            throw 'Packaged internal manifest environments must remain a JSON array.'
        }

        foreach ($environment in @($internalManifest.environments)) {
            $entrypoint = $environment.entrypoint
            if (!(Test-RelativePackagePath $entrypoint.path) -or
                ($entrypoint.workingDirectory -ne "." -and !(Test-RelativePackagePath $entrypoint.workingDirectory))) {
                throw "Unsafe archive entrypoint path or working directory."
            }
            if (-not ($environment.entrypoint.arguments -is [System.Array])) {
                throw "Packaged internal manifest entrypoint arguments must remain a JSON array for $($environment.os)/$($environment.arch)."
            }
        }
    }
}
finally {
    $archive.Dispose()
}

if ($RequireParityEligible -and $attestation.parityEligible -ne $true) {
    throw "Package build attestation is not parity eligible. Source dirty state: $($attestation.source.dirtyState)."
}

Write-Host "Validated package build attestation for $($attestation.package.packageId) $($attestation.package.packageVersion) ($actualHash)."
if ($PassThru) { return $attestation }
