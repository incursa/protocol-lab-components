[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceRoot,
    [Parameter(Mandatory)][string]$Destination,
    [Parameter(Mandatory)][string]$ToolchainPath,
    [ValidateSet('win-x64', 'linux-x64')][string]$RuntimeIdentifier = 'win-x64',
    [string[]]$DependencyRecords = @()
)

$ErrorActionPreference = 'Stop'
$SourceRoot = [IO.Path]::GetFullPath($SourceRoot)
$Destination = [IO.Path]::GetFullPath($Destination)
$ToolchainPath = [IO.Path]::GetFullPath($ToolchainPath)

$runtime = switch ($RuntimeIdentifier) {
    'win-x64' { @{ GoOs = 'windows'; GoArch = 'amd64' } }
    'linux-x64' { @{ GoOs = 'linux'; GoArch = 'amd64' } }
}

$toolchain = Get-Content -LiteralPath $ToolchainPath -Raw | ConvertFrom-Json
$expectedModules = @{}
foreach ($dependency in @($toolchain.dependencies)) {
    $modulePath = [string]$dependency.name
    if ([string]::IsNullOrWhiteSpace($modulePath) -or [string]::IsNullOrWhiteSpace([string]$dependency.version)) {
        throw 'Go toolchain dependencies must name an exact module path and version.'
    }
    if ([string]::IsNullOrWhiteSpace([string]$dependency.licenseExpression) -or
        [string]::IsNullOrWhiteSpace([string]$dependency.source)) {
        throw "Go dependency '$modulePath' must declare its SPDX license expression and exact source URL."
    }
    if ($expectedModules.ContainsKey($modulePath)) {
        throw "Go toolchain lists duplicate dependency '$modulePath'."
    }
    $expectedModules[$modulePath] = $dependency
}

if ($DependencyRecords.Count -eq 0) {
    $oldGoOs = [Environment]::GetEnvironmentVariable('GOOS', 'Process')
    $oldGoArch = [Environment]::GetEnvironmentVariable('GOARCH', 'Process')
    try {
        [Environment]::SetEnvironmentVariable('GOOS', $runtime.GoOs, 'Process')
        [Environment]::SetEnvironmentVariable('GOARCH', $runtime.GoArch, 'Process')
        $DependencyRecords = @(& go -C $SourceRoot list -buildvcs=false -deps -f '{{if and .Module (not .Module.Main)}}{{.Module.Path}}|{{.Module.Version}}|{{.Module.Dir}}{{end}}' ./cmd/quic-go-raw-load)
        if ($LASTEXITCODE -ne 0) {
            throw "go list failed while resolving $RuntimeIdentifier dependencies (exit code $LASTEXITCODE)."
        }
    }
    finally {
        [Environment]::SetEnvironmentVariable('GOOS', $oldGoOs, 'Process')
        [Environment]::SetEnvironmentVariable('GOARCH', $oldGoArch, 'Process')
    }
}

$modules = @{}
foreach ($record in @($DependencyRecords | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
    $parts = ([string]$record).Split('|', 3)
    if ($parts.Length -ne 3) {
        throw "Could not parse Go dependency record '$record'."
    }
    $modulePath, $version, $moduleRoot = $parts
    if (-not $expectedModules.ContainsKey($modulePath)) {
        throw "Go package dependency '$modulePath@$version' is missing from toolchain.json."
    }
    $expected = $expectedModules[$modulePath]
    if ($version -ne [string]$expected.version) {
        throw "Go package dependency '$modulePath' resolved to '$version'; toolchain.json pins '$($expected.version)'."
    }
    if (-not (Test-Path -LiteralPath $moduleRoot -PathType Container)) {
        throw "Go package dependency source directory is missing for '$modulePath@$version'."
    }
    $key = "$modulePath@$version"
    $modules[$key] = [ordered]@{
        path = $modulePath
        version = $version
        root = $moduleRoot
        expected = $expected
    }
}

if ($modules.Count -eq 0) {
    throw 'Go package dependency resolution returned no non-standard-library modules.'
}

if (Test-Path -LiteralPath $Destination) {
    Remove-Item -LiteralPath $Destination -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $Destination | Out-Null

$indexModules = @()
$normalizedModules = @(
    foreach ($module in $modules.Values) {
        [pscustomobject]@{
            path = [string]$module.path
            version = [string]$module.version
            root = [string]$module.root
            expected = $module.expected
        }
    }
)
$sortedModules = @(
    $normalizedModules | Sort-Object `
        @{ Expression = { $_.path }; Ascending = $true }, `
        @{ Expression = { $_.version }; Ascending = $true }
)
foreach ($module in $sortedModules) {
    $licenseFiles = @(
        Get-ChildItem -LiteralPath $module.root -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^(LICENSE|LICENCE|COPYING|NOTICE|COPYRIGHT)(\..*)?$' } |
            Sort-Object Name
    )
    if ($licenseFiles.Count -eq 0) {
        throw "No license or notice file was found for Go module '$($module.path)@$($module.version)'."
    }

    $moduleRelativeRoot = "$($module.path)@$($module.version)"
    $moduleDestination = Join-Path $Destination $moduleRelativeRoot
    New-Item -ItemType Directory -Force -Path $moduleDestination | Out-Null
    $relativeFiles = @()
    foreach ($licenseFile in $licenseFiles) {
        Copy-Item -LiteralPath $licenseFile.FullName -Destination (Join-Path $moduleDestination $licenseFile.Name) -Force
        $relativeFiles += "$moduleRelativeRoot/$($licenseFile.Name)"
    }

    $indexModules += [ordered]@{
        module = [string]$module.path
        version = [string]$module.version
        licenseExpression = [string]$module.expected.licenseExpression
        source = [string]$module.expected.source
        licenseFiles = $relativeFiles
    }
}

$index = [ordered]@{
    schemaVersion = 'protocol-lab.third-party-licenses.v1'
    runtimeIdentifier = $RuntimeIdentifier
    modules = $indexModules
}
$indexPath = Join-Path $Destination 'index.json'
$index | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $indexPath -Encoding utf8NoBOM

$writtenIndex = Get-Content -LiteralPath $indexPath -Raw | ConvertFrom-Json
foreach ($module in @($writtenIndex.modules)) {
    foreach ($relativeFile in @($module.licenseFiles)) {
        $licensePath = Join-Path $Destination ([string]$relativeFile.Replace('/', [IO.Path]::DirectorySeparatorChar))
        if (-not (Test-Path -LiteralPath $licensePath -PathType Leaf)) {
            throw "License index references a missing file: $relativeFile"
        }
    }
}
