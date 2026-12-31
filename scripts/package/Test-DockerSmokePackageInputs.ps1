[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$apache = Join-Path $PSScriptRoot 'Test-ApacheHttpImplementationPackages.ps1'
$tls = Join-Path $PSScriptRoot 'Test-TlsEndpointToolDockerPackageSmoke.ps1'
$temp = [IO.Directory]::CreateTempSubdirectory('docker-smoke-inputs-')
$packages = $temp.FullName

function Add-JsonEntry($Zip, $Name, $Content) {
    $writer = [IO.StreamWriter]::new($Zip.CreateEntry($Name).Open())
    try { $writer.Write(($Content | ConvertTo-Json -Depth 20)) }
    finally { $writer.Dispose() }
}

# Only identity metadata and entry names are needed. Never execute a fixture.
function New-Fixture([string]$Component, [string]$Fault) {
    $source = Join-Path $root $Component
    $manifest = Get-Content -LiteralPath (Join-Path $source 'protocol-lab-package.json') -Raw | ConvertFrom-Json
    $suffix = if ($Component.StartsWith('executors/')) { '.win-x64' } else { '' }
    $name = "$($manifest.packageId).$($manifest.packageVersion)$suffix.plabpkg"
    $path = Join-Path $packages $name
    $zip = [IO.Compression.ZipFile]::Open($path, 'Create')
    try {
        if ($Fault -eq 'version') { $manifest.packageVersion = '0.0.0-stale' }
        if ($Fault -eq 'id') { $manifest.packageId = 'wrong.package' }
        Add-JsonEntry $zip 'protocol-lab-package.json' $manifest
        if ($Component.StartsWith('scenarios/')) {
            $lock = Get-Content -LiteralPath (Join-Path $source 'authority-lock.json') -Raw | ConvertFrom-Json
            if ($Fault -eq 'authority') { $lock.commit = '0' * 40 }
            Add-JsonEntry $zip 'authority-lock.json' $lock
        }
        if ($suffix) {
            $id = Split-Path $Component -Leaf
            $binary = if ($Fault -eq 'runtime') { "bin/linux-x64/$id" } else { "bin/win-x64/$id.exe" }
            [void]$zip.CreateEntry($binary)
        }
        if ($Component -eq 'executors/go-tls13-executor') {
            $toolchain = Get-Content -LiteralPath (Join-Path $source 'toolchain.json') -Raw | ConvertFrom-Json
            if ($Fault -eq 'generator') { $toolchain.loadGenerator.version = '0.0.0-stale' }
            Add-JsonEntry $zip 'toolchain.json' $toolchain
        }
    }
    finally { $zip.Dispose() }
    return $path
}

function Assert-Rejected([scriptblock]$Run, [string]$Reason) {
    try { & $Run | Out-Null }
    catch {
        if ($_.Exception.Message -like "*$Reason*") { return }
        throw
    }
    throw "Expected rejection for $Reason."
}

try {
    $http = @('scenarios/http1-performance', 'executors/go-http1-executor', 'implementations/apache-http1',
              'scenarios/http2-performance', 'executors/go-http2-executor', 'implementations/apache-http2')
    $endpoint = @('scenarios/tls13-handshake-performance', 'executors/go-tls13-executor',
                  'implementations/openssl-s-server', 'implementations/gnutls-serv')
    $paths = @{}
    foreach ($component in $http + $endpoint) { $paths[$component] = New-Fixture $component }
    $checkHttp = { & $apache -OutputRoot $packages -CheckPackageInputs }
    $checkTls = { & $tls -PackageRoot $packages -CheckPackageInputs }

    $scenario = $paths['scenarios/http1-performance']
    $staleId = (Get-Content -LiteralPath (Join-Path $root "$($http[0])/protocol-lab-package.json") -Raw | ConvertFrom-Json).packageId
    $stale = Join-Path $packages "$staleId.0.0.0-stale.plabpkg"
    Copy-Item -LiteralPath $scenario -Destination $stale
    Remove-Item -LiteralPath $scenario
    Assert-Rejected $checkHttp 'Missing smoke package'
    [void](New-Fixture 'scenarios/http1-performance')
    if ((Compare-Object $paths[$http] @((& $checkHttp).FullName) -CaseSensitive -SyncWindow 0) -or
        (Compare-Object $paths[$endpoint] @((& $checkTls).FullName) -CaseSensitive -SyncWindow 0)) {
        throw 'Smoke package selection did not match the source manifests.'
    }

    foreach ($case in @(
        @{ component = $http[3]; fault = 'version'; run = $checkHttp; reason = 'identity mismatch' }
        @{ component = $http[2]; fault = 'id'; run = $checkHttp; reason = 'identity mismatch' }
        @{ component = $endpoint[0]; fault = 'authority'; run = $checkTls; reason = 'authority mismatch' }
        @{ component = $endpoint[1]; fault = 'runtime'; run = $checkTls; reason = 'missing bin/win-x64/' }
        @{ component = $endpoint[1]; fault = 'generator'; run = $checkTls; reason = 'load generator mismatch' }
    )) {
        $path = $paths[$case.component]
        Remove-Item -LiteralPath $path
        [void](New-Fixture $case.component $case.fault)
        Assert-Rejected $case.run $case.reason
        Remove-Item -LiteralPath $path
        [void](New-Fixture $case.component)
    }
    'Apache and TLS smoke package input checks passed.'
}
finally {
    if ($temp.Parent.FullName -eq (Get-Item -LiteralPath ([IO.Path]::GetTempPath())).FullName.TrimEnd([IO.Path]::DirectorySeparatorChar) -and
        $temp.Name.StartsWith('docker-smoke-inputs-')) {
        Remove-Item -LiteralPath $temp.FullName -Recurse -Force
    }
}
