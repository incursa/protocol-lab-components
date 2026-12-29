[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ProtocolLabComponentRelease.Common.ps1')
$root = (Resolve-Path "$PSScriptRoot/../..").Path
$fixtures = Join-Path $root 'fixtures/independent-peers'
$output = Join-Path $root 'artifacts/packages/independent-peers'
$graph = Get-ProtocolLabComponentReleaseGraph "$root/release/component-graph.v1.json"
$rawId = 'quic.transport.latency.echo-1kb'
$statusId = 'http3.core.status'

function Get-Digest([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-Peer([string]$Directory, [string]$Scenario, [string]$Protocol) {
    $manifest = Get-Content -LiteralPath "$root/$Directory/protocol-lab-package.json" -Raw | ConvertFrom-Json
    $id = Split-Path $Directory -Leaf
    if ($manifest.kind -eq 'implementation') {
        $claim = $manifest.providedImplementations[0]
        $entry = "implementations/$id.yaml"
        $prefix = '  '
        $suffix = ':'
    }
    else {
        $claim = $manifest.providedTestExecutors[0]
        $entry = "test-executors/$id.yaml"
        $prefix = '  - id: '
        $suffix = ''
    }
    $text = Get-Content -LiteralPath "$root/$Directory/$entry" -Raw
    $selector = [regex]::Escape("$prefix$Scenario$suffix")
    if ($manifest.entryManifests -cnotcontains $entry -or $claim.scenarios -cnotcontains $Scenario -or
        $claim.protocols -cnotcontains $Protocol -or $text -cnotmatch "(?m)^$selector\r?\n    status: supported\r?$") {
        throw "$id does not declare support for $Scenario."
    }
    $closure = Get-ProtocolLabComponentClosure -Graph $graph -ComponentId $id -Root $root
    [ordered]@{
        packageId = $manifest.packageId
        packageVersion = $manifest.packageVersion
        componentClosureDigest = $closure.componentClosureDigest
    }
}

function Build-VerifiedPackage([string]$Builder, [string]$Destination) {
    & "$PSScriptRoot/Build-${Builder}Package.ps1" -OutputRoot $Destination 6>$null
    $files = @(Get-ChildItem -LiteralPath $Destination -File -Filter '*.plabpkg')
    if ($files.Count -ne 1) { throw "Expected one archive from $Builder." }
    $path = $files[0].FullName
    & "$PSScriptRoot/Test-ProtocolLabPackageBuildAttestation.ps1" -PackagePath $path -AttestationPath "$path.build-attestation.json" -RequireParityEligible 6>$null
    $path
}

function Get-Evidence([string]$Destination) {
    $raw = Build-VerifiedPackage RawQuicScenario "$Destination/raw"
    $server = Build-VerifiedPackage CaddyHttp3 "$Destination/server"
    $client = Build-VerifiedPackage CurlHttp3Client "$Destination/client"
    $scenario = 'scenarios/quic/transport/latency-echo-1kb.yaml'
    $pack = Get-Content "$root/scenarios/raw-quic-transport/protocol-lab-package.json" -Raw | ConvertFrom-Json
    if ($pack.entryManifests -cnotcontains $scenario -or $pack.providedScenarios.scenarioId -cnotcontains $rawId) {
        throw 'Missing raw QUIC scenario declaration.'
    }
    $echoPath = "$root/scenarios/raw-quic-transport/$scenario"
    $statusPath = "$root/implementations/caddy-http3/implementations/caddy-http3.yaml"
    if ((Get-Content $echoPath) -cnotcontains "id: $rawId" -or
        (Get-Content $statusPath -Raw) -cnotmatch '(?m)^  http3\.core\.status:\r?\n    status: supported\r?\n    endpoint: /status\r?$' -or
        (Get-Content "$root/implementations/caddy-http3/docker/Caddyfile" -Raw) -cnotmatch '(?m)^\s*respond /status .* 200\r?$') {
        throw 'Scenario or status endpoint mismatch.'
    }

    $sample = Get-Content "$fixtures/observations.json" -Raw | ConvertFrom-Json
    $echo = $sample.echo
    $status = $sample.status
    if ($echo.protocol -cne 'quic' -or $echo.sentBytes -ne 1024 -or $echo.echoedBytes -ne 1024 -or
        !$echo.payloadMatched -or $echo.completedStreams -ne 1 -or $echo.latencySamples -ne 1 -or
        $echo.timeouts -ne 0 -or $echo.errors -ne 0) { throw 'QUIC echo validation failed.' }
    if ($status.protocol -cne 'h3' -or $status.method -cne 'GET' -or $status.path -cne '/status' -or
        $status.statusCode -ne 200 -or $status.fallbackDetected) { throw 'HTTP/3 status validation failed.' }

    $caddy = Get-Peer implementations/caddy-http3 $statusId h3
    $caddy.sha256 = Get-Digest $server
    $curl = Get-Peer executors/curl-http3-client $statusId h3
    $curl.sha256 = Get-Digest $client
    [ordered]@{
        evidenceKind = 'synthetic'
        observationsSha256 = Get-Digest "$fixtures/observations.json"
        workloads = @(
            [ordered]@{
                scenarioId = $rawId
                scenarioRevision = Get-Digest $echoPath
                scenarioPackage = [ordered]@{
                    packageId = $pack.packageId
                    packageVersion = $pack.packageVersion
                    sha256 = Get-Digest $raw
                }
                implementation = Get-Peer implementations/quiche-raw $rawId quic
                executor = Get-Peer executors/quic-go-raw-load $rawId quic
                validation = 'passed'
            }
            [ordered]@{
                scenarioId = $statusId
                scenarioRevision = Get-Digest $statusPath
                implementation = $caddy
                executor = $curl
                validation = 'passed'
            }
        )
    } | ConvertTo-Json -Depth 8
}

function Assert-Pins([string]$Expected, [string]$Actual) {
    if (![string]::Equals($Expected, $Actual, [StringComparison]::Ordinal)) {
        throw 'Evidence pins differ from the verified local packages, scenarios or observations.'
    }
}

$run = Join-Path $output ([guid]::NewGuid().ToString('N'))
try {
    $first = Get-Evidence "$run/first"
    $second = Get-Evidence "$run/second"
    Assert-Pins $first $second
    Set-Content -LiteralPath "$output/candidate.json" -Value $first -Encoding utf8NoBOM
    $expected = (Get-Content "$fixtures/evidence.lock.json" -Raw).TrimEnd("`r", "`n")
    Assert-Pins $expected $first
    $pins = $first | ConvertFrom-Json
    foreach ($digest in @($pins.workloads[0].scenarioPackage.sha256, $pins.workloads[1].scenarioRevision, $pins.workloads[0].executor.componentClosureDigest)) {
        $tampered = $expected.Replace($digest, ("0" * 64))
        try { Assert-Pins $tampered $first }
        catch {
            if ($_.Exception.Message -like "Evidence pins differ*") { continue }
            throw
        }
        throw "Accepted a tampered evidence digest."
    }
    $archive = Get-ChildItem -LiteralPath "$run/first/server" -Filter "*.plabpkg" -File
    & "$PSScriptRoot/Test-PackageRejections.ps1" -PackagePath $archive.FullName
    Write-Host 'Verified independent peer evidence pins across two builds.'
}
finally {
    if (Test-Path -LiteralPath $run) { Remove-Item -LiteralPath $run -Recurse -Force }
}
