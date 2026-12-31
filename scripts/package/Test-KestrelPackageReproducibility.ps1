[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputRoot
)

$ErrorActionPreference = 'Stop'
$OutputRoot = [IO.Path]::GetFullPath($OutputRoot)
if (Test-Path -LiteralPath $OutputRoot) {
    throw "Reproducibility tests require a new output directory: $OutputRoot"
}
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$commit = git -C $root rev-parse HEAD
if ($LASTEXITCODE -ne 0) { throw 'Could not identify the checkout.' }

function Invoke-KestrelBuild([string]$Builder, [string]$Runtime, [string]$Output) {
    $options = @{ OutputRoot = $Output }
    if ($Runtime) { $options.RuntimeIdentifier = $Runtime }
    & (Join-Path $PSScriptRoot "Build-Kestrel$($Builder)Package.ps1") @options | Out-Host
}

function Test-KestrelBuildPair([string]$Builder, [string]$Runtime, [string]$Executable) {
    $rid = if ($Runtime) { $Runtime } else { 'linux-x64' }
    $results = foreach ($revision in 'a', 'b') {
        # Exercise the SDK's revision input without changing the Git checkout.
        # A separate intermediate tree forces a new compile and bundle each time.
        $dir = Join-Path $OutputRoot "$Builder/$rid/$revision"
        $env:SourceRevisionId = $revision * 40
        $env:RepositoryCommit = $env:SourceRevisionId
        $env:ArtifactsPath = Join-Path $dir 'dotnet'
        $output = Join-Path $dir 'packages'
        Invoke-KestrelBuild $Builder $Runtime $output
        $files = @(Get-ChildItem -LiteralPath $output -File -Filter '*.plabpkg')
        if ($files.Count -ne 1) { throw "Expected a single $Builder package for $rid." }
        $path = $files[0].FullName
        $sidecar = "$path.build-attestation.json"
        & (Join-Path $PSScriptRoot 'Test-ProtocolLabPackageBuildAttestation.ps1') -PackagePath $path -AttestationPath $sidecar -RequireParityEligible | Out-Host
        $record = Get-Content -LiteralPath $sidecar -Raw | ConvertFrom-Json
        if ($record.source.commitSha -cne $commit -or $record.build.runtimeIdentifier -cne $rid -or
            $record.component.componentClosureDigest -notmatch '^[0-9a-f]{64}$') {
            throw "Unexpected checkout, runtime or component closure for $path."
        }
        $zip = [IO.Compression.ZipFile]::OpenRead($path)
        try {
            $reader = [IO.StreamReader]::new($zip.GetEntry('protocol-lab.internal.json').Open())
            try { $manifest = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
            $target = $manifest.environments[0]
            $os = if ($rid -eq 'win-x64') { 'windows' } else { 'linux' }
            if ($manifest.environments.Count -ne 1 -or $target.os -cne $os -or $target.arch -cne 'x64' -or
                $target.entrypoint.kind -cne 'process' -or $target.entrypoint.path -cne $Executable -or
                $zip.GetEntry($Executable).Length -le 0) {
                throw "Unexpected executable or runtime in $path."
            }
        } finally { $zip.Dispose() }
        $record
    }
    if ($results[0].component.componentClosureDigest -cne $results[1].component.componentClosureDigest -or
        $results[0].package.sha256 -cne $results[1].package.sha256) {
        throw "Revision or output path changed the $Builder package for $rid."
    }
    Write-Host "$Builder $rid reproduced $($results[0].package.sha256)"

    if ($Builder -eq 'Http1' -and $Runtime -eq 'linux-x64') {
        # A real change to the assembly version must still trip the immutable package guard.
        $env:VersionSuffix = 'changed-input'
        $env:ArtifactsPath = Join-Path $OutputRoot 'changed-input'
        try {
            Invoke-KestrelBuild $Builder $Runtime $output
            throw 'The builder accepted different bytes at the same package coordinate.'
        } catch {
            if ($_.Exception.Message -notlike 'Immutable package collision*') { throw }
        }
        if ((Get-FileHash -LiteralPath $path).Hash -ne $results[1].package.sha256) {
            throw 'The collision replaced the original archive.'
        }
    }
}

$original = @{}
foreach ($name in 'SourceRevisionId', 'RepositoryCommit', 'ArtifactsPath', 'VersionSuffix') {
    $original[$name] = [Environment]::GetEnvironmentVariable($name)
}
try {
    Test-KestrelBuildPair Http2WebSocket win-x64 'bin/win-x64/KestrelHttp2WebSocket.exe'
    Test-KestrelBuildPair Http2WebSocket linux-x64 'bin/linux-x64/KestrelHttp2WebSocket'
    Test-KestrelBuildPair Http3 '' 'bin/kestrel-http3'
    Test-KestrelBuildPair Http1 win-x64 'bin/kestrel-http1.exe'
    Test-KestrelBuildPair Http1 linux-x64 'bin/kestrel-http1'
} finally {
    foreach ($key in $original.Keys) { [Environment]::SetEnvironmentVariable($key, $original[$key]) }
}
