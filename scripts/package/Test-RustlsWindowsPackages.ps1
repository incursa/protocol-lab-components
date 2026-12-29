[CmdletBinding()]
param(
    [string]$PackageRoot = (Join-Path $PSScriptRoot '../../artifacts/packages')
)

$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'Run this smoke test on Windows.' }

$artifactParent = Join-Path $PSScriptRoot '../../artifacts/rustls-windows-smoke'
$artifactRoot = [IO.Directory]::CreateDirectory((Join-Path $artifactParent ([guid]::NewGuid().ToString('N')))).FullName
$baselineRoot = Join-Path $artifactRoot 'baseline'
$package = @(Get-ChildItem -LiteralPath $PackageRoot -File -Filter 'org.protocol-lab.components.implementation.rustls-tls13.*.win-x64.plabpkg')
if ($package.Count -ne 1) { throw "Expected one Windows Rustls TLS 1.3 target package, found $($package.Count)." }
[IO.Compression.ZipFile]::ExtractToDirectory($package[0].FullName, $baselineRoot)
$manifest = Get-Content -LiteralPath (Join-Path $baselineRoot 'protocol-lab-package.json') -Raw | ConvertFrom-Json
$entry = Get-Content -LiteralPath (Join-Path $baselineRoot 'protocol-lab.internal.json') -Raw | ConvertFrom-Json
$windowsEntry = @($entry.environments | Where-Object { $_.os -eq 'windows' -and $_.arch -eq 'x64' })
if ($manifest.schemaVersion -ne 'protocol-lab-package-v2' -or $windowsEntry.Count -ne 1 -or
    $windowsEntry[0].entrypoint.path -ne 'bin/win-x64/rustls-tls13.exe') {
    throw 'The extracted Rustls TLS 1.3 package has an invalid Windows entrypoint.'
}

$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = Join-Path $baselineRoot $windowsEntry[0].entrypoint.path
$start.WorkingDirectory = $baselineRoot
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardOutput = $true
$start.RedirectStandardError = $true
$start.Environment['PLAB_SCENARIO_ID'] = 'tls.handshake.full'
$start.Environment['PLAB_LISTEN_ADDRESS'] = '127.0.0.1:0'
$start.Environment['PLAB_TLS_CERT_FILE'] = Join-Path $baselineRoot 'certs/leaf.pem'
$start.Environment['PLAB_TLS_KEY_FILE'] = Join-Path $baselineRoot 'certs/leaf-key.pem'

$process = [Diagnostics.Process]::Start($start)
try {
    $stderr = $process.StandardError.ReadToEndAsync()
    $line = $process.StandardOutput.ReadLineAsync().WaitAsync([TimeSpan]::FromSeconds(15)).GetAwaiter().GetResult()
    if ($line) { Set-Content -LiteralPath (Join-Path $artifactRoot 'baseline.stdout.log') -Value $line }
    $ready = if ($line) { ConvertFrom-Json -InputObject $line }
    if ($ready.eventName -ne 'ready' -or $ready.implementationId -ne 'rustls-tls13' -or
        $ready.scenarioId -ne 'tls.handshake.full' -or $ready.tlsVersion -ne 'TLS1.3') {
        throw 'The extracted Rustls TLS 1.3 target did not emit its readiness record.'
    }
}
finally {
    if (-not $process.HasExited) { $process.Kill() }
    $process.WaitForExit()
    Set-Content -LiteralPath (Join-Path $artifactRoot 'baseline.stderr.log') -Value $stderr.GetAwaiter().GetResult()
    $process.Dispose()
}

& (Join-Path $PSScriptRoot 'Test-Tls13EarlyDataThreePackageSmoke.ps1') `
    -PackageRoot $PackageRoot `
    -ArtifactRoot (Join-Path $artifactRoot 'early-data') |
    Set-Content -LiteralPath (Join-Path $artifactRoot 'early-data-proof.json')
