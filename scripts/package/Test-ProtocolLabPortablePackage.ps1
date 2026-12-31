[CmdletBinding()]
param(
    [string]$Root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path,
    [string]$OutputRoot = (Join-Path $Root 'artifacts/packages/envelope-tests')
)

$ErrorActionPreference = 'Stop'
$writer = Join-Path $PSScriptRoot 'Build-ProtocolLabPortablePackage.ps1'
$validator = Join-Path $PSScriptRoot 'Validate-ProtocolLabComponentManifests.ps1'
$testRoot = Join-Path $OutputRoot ([IO.Path]::GetRandomFileName())
$fixture = Join-Path $testRoot 'fixture'
$fixtureManifest = Join-Path $fixture 'protocol-lab-package.json'

function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
    try { & $Action }
    catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        return
    }
    throw "Expected rejection matching '$Reason'."
}

function Test-Envelope([string]$Native, [string]$Id, [string]$Version, [string]$Schema, [string]$Domain) {
    $digest = (Get-FileHash -LiteralPath $Native).Hash.ToLowerInvariant()
    $result = & $writer -PackagePath $Native -AllowDirtySource
    $repeat = & $writer -PackagePath $Native -AllowDirtySource
    if ($result.Path -cne (Join-Path (Split-Path $Native) "$Id.$Version.nupkg") -or
        $result.Domain -cne $Domain -or $result.NativeSha256 -cne $digest -or
        $result.EnvelopeSha256 -cne $repeat.EnvelopeSha256 -or
        $result.EnvelopeSha256 -ne (Get-FileHash -LiteralPath $result.Path).Hash) {
        throw 'Unexpected envelope name, domain or digest.'
    }

    $zip = [IO.Compression.ZipFile]::OpenRead($result.Path)
    try {
        if ($zip.Entries.Count -ne 4 -or !$zip.GetEntry('[Content_Types].xml') -or !$zip.GetEntry('_rels/.rels')) {
            throw 'Expected only the four portable package parts.'
        }
        $stream = $zip.GetEntry('tools/package.plabpkg').Open()
        try {
            if ((Get-FileHash -InputStream $stream).Hash -ne $digest) { throw 'Native payload changed.' }
        }
        finally { $stream.Dispose() }
        $reader = [IO.StreamReader]::new($zip.GetEntry("$Id.nuspec").Open())
        try { $metadata = ([xml]$reader.ReadToEnd()).package.metadata }
        finally { $reader.Dispose() }
        if ($metadata.id -cne $Id -or $metadata.version -cne $Version -or
            $metadata.authors -cne 'Protocol Lab' -or $metadata.dependencies -or
            $metadata.tags -cne "protocol-lab protocol-lab-$Schema scenario-pack" -or
            $metadata.description -cne "Protocol Lab $Schema scenario-pack payload. SHA-256 $digest") {
            throw 'Envelope metadata differs from the native package.'
        }
    }
    finally { $zip.Dispose() }
    return $result.Path
}

function Test-FixtureManifest {
    $manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $fixtureManifest -Encoding utf8NoBOM
    & $validator -Root $fixture
}

New-Item -ItemType Directory -Path (Join-Path $fixture 'scenarios') -Force | Out-Null
try {
    & (Join-Path $PSScriptRoot 'Build-Http1PerformanceScenarioPackage.ps1') -Root $Root -OutputRoot $testRoot -AllowDirtySource
    $v2 = Get-Content -LiteralPath (Join-Path $Root 'scenarios/http1-performance/protocol-lab-package.json') -Raw | ConvertFrom-Json
    $native = Join-Path $testRoot "$($v2.packageId).$($v2.packageVersion).plabpkg"
    $envelope = Test-Envelope $native "protocol-lab.$($v2.packageId)" $v2.packageVersion 'v2' 'networking'

    # This fixture is independent of every modeled package and release pin.
    $manifest = [ordered]@{
        schemaVersion = 'protocol-lab-package-v3'
        domain = 'algorithms.sorting'
        packageId = 'Example.Scenario'
        packageVersion = '1.2.3+local'
        kind = 'scenario-pack'
        entryManifests = @('scenarios/order.yaml')
        providedScenarios = @([ordered]@{ scenarioId = 'sorting.order' })
    }
    "id: sorting.order`ndomain: algorithms.sorting" | Set-Content -LiteralPath (Join-Path $fixture 'scenarios/order.yaml')
    @'
{
  "schemaVersion": "protocol-lab-internal-execution-v1",
  "environments": [{
    "os": "windows", "arch": "x64",
    "entrypoint": { "kind": "pwsh", "path": "validate.ps1", "arguments": [], "workingDirectory": "." }
  }],
  "dependencies": {
    "requiresDotNet": false, "requiresDocker": false, "requiresPwsh": true,
    "requiresBash": false, "requiresGo": false, "requiredCapabilities": []
  }
}
'@ | Set-Content -LiteralPath (Join-Path $fixture 'protocol-lab.internal.json')
    @'
if ((Get-Content (Join-Path $PSScriptRoot 'scenarios/order.yaml'))[0] -cne 'id: sorting.order') { throw 'Unexpected scenario.' }
'@ | Set-Content -LiteralPath (Join-Path $fixture 'validate.ps1')
    Test-FixtureManifest
    & (Join-Path $PSScriptRoot 'Build-ProtocolLabComponentPackage.ps1') -Root $Root -ComponentPath $fixture -OutputRoot $testRoot -AllowDirtySource
    $v3Native = Join-Path $testRoot 'Example.Scenario.1.2.3+local.plabpkg'
    $mappedId = 'protocol-lab.sha256-6a2039b091e14e396483dfeb15848ac8445a7e182790029c327927c380870193'
    $mappedVersion = '0.0.0-plab.v2d1f244e42386f7e47b4c008601bb98fdc0477a9ec24038183394ba32038e825'
    $null = Test-Envelope $v3Native $mappedId $mappedVersion 'v3' $manifest.domain

    $graphPath = Join-Path $fixture 'graph.json'
    $pin = @{ id = 'protocol-lab-package-v3'; repository = 'protocol-lab'; version = 'v3' }
    $graph = @{
        schemaVersion = 'protocol-lab.component-graph.v1'
        sharedInputs = @()
        unmodeledPackagePolicy = 'validate-all-and-full-build-dry-run-no-release'
        components = @(@{
            id = 'sorting'; packageId = $manifest.packageId; packageRoot = '.'
            build = @{ script = 'validate.ps1' }
            inputs = @{ payload = @(); buildRecipe = @(); fixtures = @(); contracts = @($pin) }
            dependsOn = @(); reverseDependencies = @()
        })
    }
    $checkGraph = Join-Path $PSScriptRoot 'Test-ProtocolLabComponentReleaseGraph.ps1'
    $graph | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $graphPath
    $null = & $checkGraph -Root $fixture -GraphPath $graphPath
    $pin.version = 'v2'
    $graph | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $graphPath
    Assert-Rejected { & $checkGraph -Root $fixture -GraphPath $graphPath } 'contract pin must match'

    $manifest.providedScenarios[0].protocols = @()
    Test-FixtureManifest
    $manifest.domain = 'networking'
    "id: sorting.order`ndomain: networking`nprotocol: h3" | Set-Content -LiteralPath (Join-Path $fixture 'scenarios/order.yaml')
    Assert-Rejected { Test-FixtureManifest } 'nonempty for networking'
    $manifest.providedScenarios[0].protocols = @('h3')
    Test-FixtureManifest
    $manifest.schemaVersion = 'protocol-lab-package-v2'
    Assert-Rejected { Test-FixtureManifest } 'v2 cannot declare a domain'
    $manifest.schemaVersion = 'protocol-lab-package-v4'
    Assert-Rejected { Test-FixtureManifest } 'Unsupported package schemaVersion'
    $manifest.schemaVersion = 'protocol-lab-package-v3'
    foreach ($bad in 'bad+domain', 'domain with spaces', "domain`n", @('networking'), $null) {
        $manifest.domain = $bad
        Assert-Rejected { Test-FixtureManifest } 'requires a domain token'
    }
    $manifest.Remove('domain')
    Assert-Rejected { Test-FixtureManifest } 'requires a domain token'

    [IO.File]::WriteAllText($envelope, 'retained')
    Assert-Rejected { & $writer $native -AllowDirtySource } 'Immutable envelope collision'
    if ([IO.File]::ReadAllText($envelope) -cne 'retained') { throw 'Overwrote an existing envelope.' }
    [IO.File]::AppendAllText($native, 'changed')
    Assert-Rejected { & $writer $native -AllowDirtySource } 'SHA-256 does not match'
}
finally {
    Remove-Item -LiteralPath $testRoot -Recurse -Force
}

Write-Host 'Validated portable package identity, payload, domains, immutability and rejection cases.'
