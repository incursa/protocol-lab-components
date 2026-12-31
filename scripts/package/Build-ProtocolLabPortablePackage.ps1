[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PackagePath,
    [string]$OutputRoot = (Split-Path -Parent (Resolve-Path -LiteralPath $PackagePath).Path),
    [switch]$AllowDirtySource
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PackagePaths.ps1')

function Get-TextDigest([string]$Text) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

$native = Get-Item -LiteralPath $PackagePath
if ($native.Extension -ne '.plabpkg' -or $native.Length -gt 64MB) {
    throw 'Expected a native .plabpkg of at most 64 MiB.'
}
$attestationPath = "$($native.FullName).build-attestation.json"
& (Join-Path $PSScriptRoot 'Test-ProtocolLabPackageBuildAttestation.ps1') -PackagePath $native.FullName `
    -AttestationPath $attestationPath -RequireParityEligible:(-not $AllowDirtySource)
$attestation = Get-Content -LiteralPath $attestationPath -Raw | ConvertFrom-Json

# Take one snapshot so the metadata digest always describes the embedded bytes.
$payload = [IO.File]::ReadAllBytes($native.FullName)
$digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($payload)).ToLowerInvariant()
$archive = [IO.Compression.ZipArchive]::new([IO.MemoryStream]::new($payload, $false))
try { $manifest = Assert-PackageArchivePaths -Archive $archive -PassThru }
finally { $archive.Dispose() }
$domain = Get-ProtocolLabPackageDomain $manifest
$id = $manifest.packageId
$version = $manifest.packageVersion
$kind = $manifest.kind
if ($id -isnot [string] -or $id -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_.:-]*\z' -or
    $version -isnot [string] -or [string]::IsNullOrWhiteSpace($version) -or
    $kind -isnot [string] -or $kind -cnotin 'implementation', 'test-executor', 'scenario-pack', 'toolchain') {
    throw 'Invalid native package identity or kind.'
}
if ($digest -ne $attestation.package.sha256 -or $id -cne $attestation.package.packageId -or
    $version -cne $attestation.package.packageVersion) {
    throw 'Native package identity or digest differs from its attestation.'
}

# Use reversible names where NuGet preserves them. Reserve both fallback
# prefixes so a literal native key cannot alias a mapped key.
if ($id.Length -gt 80 -or $id.StartsWith('sha256-', [StringComparison]::Ordinal) -or
    $id -cnotmatch '\A[a-z0-9]+(?:[._-][a-z0-9]+)*\z') {
    $id = 'sha256-' + (Get-TextDigest $id)
}
$id = 'protocol-lab.' + $id
if ($version.Length -gt 64 -or $version.StartsWith('0.0.0-plab.', [StringComparison]::Ordinal) -or
    $version -cnotmatch '\A(?:0|[1-9][0-9]{0,8})(?:\.(?:0|[1-9][0-9]{0,8})){2}(?:-[a-z][a-z0-9-]*)?\z') {
    $version = '0.0.0-plab.v' + (Get-TextDigest $version)
}

# This data-only profile uses exact UTF-8 parts. All substitutions above
# are restricted to XML-safe tokens, mapped identifiers and hex digests.
$schema = $manifest.schemaVersion.Split('-')[-1]
$utf8 = [Text.Encoding]::UTF8
$nuspec = @"
<package xmlns="http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd"><metadata><id>$id</id><version>$version</version><authors>Protocol Lab</authors><description>Protocol Lab $schema $kind payload. SHA-256 $digest</description><tags>protocol-lab protocol-lab-$schema $kind</tags></metadata></package>
"@
$types = @'
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="nuspec" ContentType="application/octet"/><Default Extension="plabpkg" ContentType="application/octet-stream"/></Types>
'@
$relationships = @"
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Type="http://schemas.microsoft.com/packaging/2010/07/manifest" Target="/$id.nuspec" Id="manifest"/></Relationships>
"@
$parts = [ordered]@{
    "$id.nuspec" = $utf8.GetBytes($nuspec)
    '[Content_Types].xml' = $utf8.GetBytes($types)
    '_rels/.rels' = $utf8.GetBytes($relationships)
    'tools/package.plabpkg' = $payload
}

$directory = New-Item -ItemType Directory -Force -Path $OutputRoot
$path = Join-Path $directory.FullName "$id.$version.nupkg"
$candidate = Join-Path $directory.FullName ([IO.Path]::GetRandomFileName())
try {
    $zip = [IO.Compression.ZipFile]::Open($candidate, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($part in $parts.GetEnumerator()) {
            $entry = $zip.CreateEntry($part.Key, [IO.Compression.CompressionLevel]::NoCompression)
            $entry.LastWriteTime = [DateTimeOffset]::new(2000, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
            $stream = $entry.Open()
            try { $stream.Write($part.Value, 0, $part.Value.Length) }
            finally { $stream.Dispose() }
        }
    }
    finally { $zip.Dispose() }
    if ((Get-Item -LiteralPath $candidate).Length -gt 64MB) { throw 'Portable envelope exceeds 64 MiB.' }
    $hash = (Get-FileHash -LiteralPath $candidate -Algorithm SHA256).Hash.ToLowerInvariant()
    if (Test-Path -LiteralPath $path) {
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $hash) {
            throw "Immutable envelope collision at '$path'."
        }
    }
    else {
        [IO.File]::Move($candidate, $path)
    }
}
finally {
    [IO.File]::Delete($candidate)
}

[pscustomobject]@{
    Path = $path
    Domain = $domain
    NativeSha256 = $digest
    EnvelopeSha256 = $hash
    ParityEligible = $attestation.parityEligible
}
