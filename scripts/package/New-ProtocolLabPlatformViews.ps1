[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$IndexPath,
    [Parameter(Mandatory)][string]$OutputRoot
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PackagePaths.ps1')

function Read-Manifest([IO.Compression.ZipArchive]$Archive, [string]$Name) {
    $entry = $Archive.GetEntry($Name)
    if (!$entry -or $entry.Length -gt 1MB) { throw "Missing or oversized $Name." }
    $reader = [IO.StreamReader]::new($entry.Open())
    try { return $reader.ReadToEnd() | ConvertFrom-Json }
    finally { $reader.Dispose() }
}

function Get-Platform([string]$Name) {
    switch -CaseSensitive ($Name) {
        'linux-x64' { return 'linux-x64' }
        'windows-x64' { return 'win-x64' }
        'win-x64' { return 'win-x64' }
        default { throw "Unsupported platform '$Name'." }
    }
}

function Get-DeclaredPlatforms($Archive, $Row) {
    $public = Read-Manifest $Archive 'protocol-lab-package.json'
    if ($public.packageId -isnot [string] -or $public.packageVersion -isnot [string] -or
        $public.packageId -cne $Row.packageId -or $public.packageVersion -cne $Row.packageVersion -or
        $Row.kind -isnot [string] -or $public.kind -cne $Row.kind -or $public.schemaVersion -cnotin 'protocol-lab-package-v2', 'protocol-lab-package-v3') {
        throw "Native package identity differs from the index for '$($Row.artifactName)'."
    }
    $execution = Read-Manifest $Archive 'protocol-lab.internal.json'
    if ($execution.schemaVersion -cne 'protocol-lab-internal-execution-v1' -or
        $execution.environments -isnot [array] -or !$execution.environments.Count) {
        throw "Missing execution environments for '$($Row.artifactName)'."
    }

    $targets = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($envEntry in $execution.environments) {
        $entry = $envEntry.entrypoint
        if ($envEntry.os -cnotin 'linux', 'windows' -or $envEntry.arch -cne 'x64' -or
            $entry.kind -cnotin 'process', 'pwsh', 'bash' -or !$Archive.GetEntry($entry.path)) {
            throw "Invalid platform or missing entrypoint in '$($Row.artifactName)'."
        }
        $platform = Get-Platform "$($envEntry.os)-$($envEntry.arch)"
        if (!$targets.Add($platform)) { throw "Ambiguous environment '$platform' in '$($Row.artifactName)'." }
    }

    # Older indexes serialize a single runtimeIdentifier as a scalar.
    $claims = @($Row.runtimeIdentifiers)
    if ($claims.Count -ne $targets.Count) { throw "Platform count mismatch for '$($Row.artifactName)'." }
    $remaining = [Collections.Generic.HashSet[string]]::new($targets, [StringComparer]::Ordinal)
    foreach ($claim in $claims) {
        if ($claim -isnot [string] -or !$remaining.Remove((Get-Platform $claim))) {
            throw "Platform mismatch for '$($Row.artifactName)'."
        }
    }
    return $targets | Sort-Object
}

$source = (Get-Item -LiteralPath $IndexPath).Directory.FullName
$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputRoot)
$relative = [IO.Path]::GetRelativePath($source, $destination)
if ($relative -notmatch '\A\.\.([\\/]|\z)' -and ![IO.Path]::IsPathRooted($relative)) {
    throw 'OutputRoot must be outside the source directory.'
}
if (Test-Path -LiteralPath $destination) { throw 'OutputRoot must not already exist.' }
$index = Get-Content -LiteralPath $IndexPath -Raw | ConvertFrom-Json
$commit = $index.repository.commit
if ($index.schemaVersion -cne 'protocol-lab-package-index-v1' -or $commit -isnot [string] -or $commit -cnotmatch '\A[a-f0-9]{40}(?:[a-f0-9]{24})?\z' -or
    $index.packages -isnot [array] -or !$index.packages.Count -or $index.packages.Count -ne $index.packageCount) {
    throw 'Expected a complete package index with a source commit and accurate package count.'
}

$files = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($item in Get-ChildItem -LiteralPath $source -File -Force) {
    if ($item.Name -match '\.plabpkg(?:\.build-attestation\.json)?\z') {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked package paths are not supported.' }
        [void]$files.Add($item.Name)
    }
}
$views = [ordered]@{}
foreach ($platform in 'linux-x64', 'win-x64') {
    $views[$platform] = [Collections.Generic.SortedDictionary[string,object]]::new([StringComparer]::Ordinal)
}
foreach ($row in $index.packages) {
    $name = $row.artifactName
    $record = $row.buildAttestation
    if ($name -isnot [string] -or $name -cnotmatch '\A[^/]+\.plabpkg\z' -or
        $record.artifactName -isnot [string] -or $record.artifactName -cne "$name.build-attestation.json" -or
        !(Test-RelativePackagePath $name) -or !(Test-RelativePackagePath $record.artifactName)) {
        throw "Expected safe adjacent package and attestation leaf names."
    }
    if (!$files.Remove($name) -or !$files.Remove($record.artifactName)) {
        throw "Missing or repeated package or attestation '$name'."
    }
    $path = Join-Path $source $name
    $sidecar = Join-Path $source $record.artifactName
    if ($row.packageId -isnot [string] -or $row.packageId -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_.:-]*\z' -or
        $row.packageVersion -isnot [string] -or [string]::IsNullOrWhiteSpace($row.packageVersion) -or
        $row.sha256 -isnot [string] -or $record.sha256 -isnot [string] -or
        $row.sha256 -cnotmatch '\A[a-f0-9]{64}\z' -or $record.sha256 -cnotmatch '\A[a-f0-9]{64}\z' -or
        $record.status -cne 'passed' -or $record.parityEligible -isnot [bool] -or !$record.parityEligible -or
        $record.sourceCommitSha -cne $commit -or $row.sizeBytes -ne (Get-Item -LiteralPath $path).Length) {
        throw "Invalid package or attestation metadata for '$name'."
    }
    $proof = & (Join-Path $PSScriptRoot 'Test-ProtocolLabPackageBuildAttestation.ps1') -PackagePath $path `
        -AttestationPath $sidecar -ExpectedAttestationSha256 $record.sha256 -RequireParityEligible -PassThru 6>$null
    $coordinate = "$($row.packageId)@$($row.packageVersion)"
    if ($proof.source.commitSha -cne $commit -or
        $proof.package.packageId -cne $row.packageId -or $proof.package.packageVersion -cne $row.packageVersion -or
        $proof.package.sha256 -cne $row.sha256) {
        throw "Index and build attestation disagree for '$name'."
    }
    $archive = [IO.Compression.ZipFile]::OpenRead($path)
    try { $targets = @(Get-DeclaredPlatforms $archive $row) }
    finally { $archive.Dispose() }

    $selection = [ordered]@{
        packageId = $row.packageId
        packageVersion = $row.packageVersion
        kind = $row.kind
        artifactName = $name
        sha256 = $row.sha256
        runtimeIdentifiers = $targets
        buildAttestation = [ordered]@{ artifactName = $record.artifactName; sha256 = $record.sha256 }
    }
    foreach ($platform in $targets) {
        if ($views[$platform].ContainsKey($coordinate)) { throw "Duplicate coordinate '$coordinate' on '$platform'." }
        $views[$platform].Add($coordinate, $selection)
    }
}
if ($files.Count) { throw 'The source directory contains packages or attestations missing from the index.' }

# Expose both views together only after validating every native archive.
$parent = Split-Path -Parent $destination
$stage = Join-Path $parent ([IO.Path]::GetRandomFileName())
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    $checksums = foreach ($platform in $views.Keys) {
        $dir = New-Item -ItemType Directory -Path (Join-Path $stage $platform)
        $view = [ordered]@{
            schemaVersion = 'protocol-lab-platform-view-v1'
            platform = $platform
            sourceCommitSha = $commit
            packageCount = $views[$platform].Count
            packages = @($views[$platform].Values)
        }
        $json = $view | ConvertTo-Json -Depth 8 -Compress
        $indexPathInView = Join-Path $dir.FullName 'package-index.json'
        [IO.File]::WriteAllText($indexPathInView, $json, [Text.UTF8Encoding]::new($false))
        $digest = (Get-FileHash -LiteralPath $indexPathInView -Algorithm SHA256).Hash.ToLowerInvariant()
        "$digest  $platform/package-index.json"
    }
    # Keep paths relative to the downloaded views and line endings portable.
    [IO.File]::WriteAllText((Join-Path $stage 'SHA256SUMS.txt'), ($checksums -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
    [IO.Directory]::Move($stage, $destination)
}
finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
