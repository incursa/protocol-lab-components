[CmdletBinding()]
param(
    [string]$Root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path,

    [string]$OutputRoot = (Join-Path $Root 'artifacts/packages'),

    [switch]$Clean,

    [string[]]$ImportedPackageBuildKey = @()
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.IO.Compression.FileSystem
. (Join-Path $PSScriptRoot 'PackagePaths.ps1')

function Get-RelativePath {
    param(
        [Parameter(Mandatory)][string]$BasePath,
        [Parameter(Mandatory)][string]$Path
    )

    return [System.IO.Path]::GetRelativePath($BasePath, $Path).Replace('\', '/')
}

function Assert-PathIsUnderRoot {
    param(
        [Parameter(Mandatory)][string]$CandidatePath,
        [Parameter(Mandatory)][string]$ExpectedRoot
    )

    $resolvedRoot = [System.IO.Path]::GetFullPath($ExpectedRoot)
    $resolvedCandidate = [System.IO.Path]::GetFullPath($CandidatePath)
    if (-not $resolvedCandidate.StartsWith($resolvedRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to clean output path outside repository root: $resolvedCandidate"
    }
}

function Assert-DockerEngineAvailable {
    $docker = Get-Command docker -ErrorAction SilentlyContinue
    if ($null -eq $docker) {
        throw 'The full ProtocolLab component catalog requires Docker Engine. Install Docker Desktop or Docker Engine, ensure docker is on PATH, and retry.'
    }

    $serverVersion = @(& $docker.Source version --format '{{.Server.Version}}' 2>$null)
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($serverVersion -join ' ').Trim())) {
        throw 'The Docker CLI is available, but the Docker Engine is not responding. Start the Docker service and retry the full ProtocolLab component catalog build.'
    }
}

function Read-ZipJsonEntry {
    param(
        [Parameter(Mandatory)][System.IO.Compression.ZipArchive]$Archive,
        [Parameter(Mandatory)][string]$EntryName
    )

    $entry = $Archive.Entries | Where-Object { $_.FullName -eq $EntryName } | Select-Object -First 1
    if ($null -eq $entry) {
        return $null
    }

    $stream = $entry.Open()
    try {
        $reader = [System.IO.StreamReader]::new($stream)
        try {
            return ($reader.ReadToEnd() | ConvertFrom-Json)
        }
        finally {
            $reader.Dispose()
        }
    }
    finally {
        $stream.Dispose()
    }
}

function ConvertTo-StringArray {
    param([AllowNull()]$Value)

    if ($null -eq $Value) {
        return @()
    }

    return @($Value | ForEach-Object { [string]$_ })
}

function Get-PackageBuildKey {
    param([Parameter(Mandatory)]$Build)

    $arguments = ConvertTo-StringArray -Value $Build.arguments
    if ($arguments.Count -eq 0) {
        return [string]$Build.componentPath
    }

    return '{0}|{1}' -f $Build.componentPath, ($arguments -join ',')
}

function Get-ProvidedIds {
    param([Parameter(Mandatory)]$Manifest)

    $ids = [System.Collections.Generic.List[string]]::new()
    foreach ($provided in @($Manifest.providedImplementations)) {
        if ($provided.implementationId) {
            [void]$ids.Add([string]$provided.implementationId)
        }
    }

    foreach ($provided in @($Manifest.providedTestExecutors)) {
        if ($provided.testExecutorId) {
            [void]$ids.Add([string]$provided.testExecutorId)
        }
    }

    foreach ($provided in @($Manifest.providedScenarios)) {
        if ($provided.scenarioId) {
            [void]$ids.Add([string]$provided.scenarioId)
        }
    }

    foreach ($provided in @($Manifest.providedSuites)) {
        if ($provided.suiteId) {
            [void]$ids.Add([string]$provided.suiteId)
        }
    }

    foreach ($provided in @($Manifest.providedLoadProfiles)) {
        if ($provided.loadProfileId) {
            [void]$ids.Add([string]$provided.loadProfileId)
        }
    }

    return @($ids)
}

function Get-PackageArtifactInspection {
    param(
        [Parameter(Mandatory)][System.IO.FileInfo]$Artifact,
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$OutputRoot,
        [Parameter(Mandatory)]$Build
    )

    $hash = Get-FileHash -LiteralPath $Artifact.FullName -Algorithm SHA256
    $attestationPath = "$($Artifact.FullName).build-attestation.json"
    if (-not (Test-Path -LiteralPath $attestationPath -PathType Leaf)) {
        throw "$($Artifact.Name): missing build attestation '$attestationPath'."
    }

    & (Join-Path $PSScriptRoot 'Test-ProtocolLabPackageBuildAttestation.ps1') `
        -PackagePath $Artifact.FullName `
        -AttestationPath $attestationPath `
        -RequireParityEligible
    if ($LASTEXITCODE -is [int] -and $LASTEXITCODE -ne 0) {
        throw "$($Artifact.Name): build attestation validation failed with exit code $LASTEXITCODE."
    }

    $attestationFile = Get-Item -LiteralPath $attestationPath
    $attestationHash = Get-FileHash -LiteralPath $attestationPath -Algorithm SHA256
    $attestation = Get-Content -LiteralPath $attestationPath -Raw | ConvertFrom-Json
    $zip = [System.IO.Compression.ZipFile]::OpenRead($Artifact.FullName)
    try {
        $publicManifestEntry = $zip.Entries | Where-Object { $_.FullName -eq 'protocol-lab-package.json' } | Select-Object -First 1
        $internalManifestEntry = $zip.Entries | Where-Object { $_.FullName -eq 'protocol-lab.internal.json' } | Select-Object -First 1

        if ($null -eq $publicManifestEntry) {
            throw "$($Artifact.Name): missing root protocol-lab-package.json."
        }

        if ($null -eq $internalManifestEntry) {
            throw "$($Artifact.Name): missing root protocol-lab.internal.json."
        }

        $publicManifest = Read-ZipJsonEntry -Archive $zip -EntryName 'protocol-lab-package.json'
        $internalManifest = Read-ZipJsonEntry -Archive $zip -EntryName 'protocol-lab.internal.json'

        $domain = Get-ProtocolLabPackageDomain $publicManifest

        if ($internalManifest.schemaVersion -ne 'protocol-lab-internal-execution-v1') {
            throw "$($Artifact.Name): protocol-lab.internal.json has schemaVersion '$($internalManifest.schemaVersion)'."
        }

        $runtimeIdentifiers = @(
            $internalManifest.environments | ForEach-Object {
                if ($_.os -and $_.arch) {
                    "$($_.os)-$($_.arch)"
                }
            }
        )

        return [ordered]@{
            packageId = [string]$publicManifest.packageId
            packageVersion = [string]$publicManifest.packageVersion
            manifestSchemaVersion = [string]$publicManifest.schemaVersion
            domain = $domain
            kind = [string]$publicManifest.kind
            displayName = [string]$publicManifest.displayName
            artifactName = $Artifact.Name
            artifactPath = Get-RelativePath -BasePath $Root -Path $Artifact.FullName
            artifactRootPath = Get-RelativePath -BasePath $Root -Path $OutputRoot
            sizeBytes = $Artifact.Length
            sha256 = $hash.Hash.ToLowerInvariant()
            runtimeIdentifiers = ConvertTo-StringArray -Value $runtimeIdentifiers
            entryManifests = ConvertTo-StringArray -Value $publicManifest.entryManifests
            providedComponentIds = Get-ProvidedIds -Manifest $publicManifest
            builderScript = $Build.script
            buildArguments = ConvertTo-StringArray -Value $Build.arguments
            sourceComponentPath = $Build.componentPath
            buildAttestation = [ordered]@{
                status = 'passed'
                artifactName = $attestationFile.Name
                artifactPath = Get-RelativePath -BasePath $Root -Path $attestationFile.FullName
                sha256 = $attestationHash.Hash.ToLowerInvariant()
                parityEligible = [bool]$attestation.parityEligible
                sourceCommitSha = [string]$attestation.source.commitSha
            }
            archiveInspection = [ordered]@{
                hasPublicManifest = $true
                hasInternalManifest = $true
                entryCount = $zip.Entries.Count
            }
        }
    }
    finally {
        $zip.Dispose()
    }
}

function Write-PackageIndexMarkdown {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Index
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    [void]$lines.Add('# ProtocolLab Component Package Index')
    [void]$lines.Add('')
    [void]$lines.Add(('Generated at: `{0}`' -f $Index.generatedAtUtc))
    [void]$lines.Add('')
    [void]$lines.Add('| Package | Version | Kind | Artifact | SHA-256 | Build attestation |')
    [void]$lines.Add('| --- | --- | --- | --- | --- | --- |')

    foreach ($package in $Index.packages) {
        [void]$lines.Add(('| `{0}` | `{1}` | `{2}` | `{3}` | `{4}` | `{5}` |' -f $package.packageId, $package.packageVersion, $package.kind, $package.artifactName, $package.sha256, $package.buildAttestation.artifactName))
    }

    $lines | Set-Content -LiteralPath $Path -Encoding utf8
}

function Write-ValidationSummaryMarkdown {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Summary
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    [void]$lines.Add('# ProtocolLab Component Package Validation Summary')
    [void]$lines.Add('')
    [void]$lines.Add(('Generated at: `{0}`' -f $Summary.generatedAtUtc))
    [void]$lines.Add('')
    [void]$lines.Add("| Check | Status |")
    [void]$lines.Add("| --- | --- |")
    [void]$lines.Add(('| Manifest validation | `{0}` |' -f $Summary.manifestValidation.status))
    [void]$lines.Add(('| Package archive inspection | `{0}` |' -f $Summary.archiveInspection.status))
    [void]$lines.Add(('| Built artifact count | `{0}` |' -f $Summary.archiveInspection.artifactCount))
    [void]$lines.Add(('| Build attestation validation | `{0}` |' -f $Summary.buildAttestationValidation.status))
    [void]$lines.Add(('| Valid build attestations | `{0}` |' -f $Summary.buildAttestationValidation.attestationCount))
    [void]$lines.Add('')
    [void]$lines.Add('## Builders')
    [void]$lines.Add('')
    [void]$lines.Add('| Component | Script | Arguments | Artifacts | Status |')
    [void]$lines.Add('| --- | --- | --- | --- | --- |')

    foreach ($builder in $Summary.builders) {
        $arguments = if ($builder.arguments.Count -gt 0) { $builder.arguments -join ' ' } else { '' }
        $artifacts = if ($builder.artifacts.Count -gt 0) { $builder.artifacts -join '<br>' } else { '' }
        [void]$lines.Add(('| `{0}` | `{1}` | `{2}` | {3} | `{4}` |' -f $builder.componentPath, $builder.script, $arguments, $artifacts, $builder.status))
    }

    $lines | Set-Content -LiteralPath $Path -Encoding utf8
}

$Root = (Resolve-Path $Root).Path
$OutputRoot = [System.IO.Path]::GetFullPath($OutputRoot)
Assert-PathIsUnderRoot -CandidatePath $OutputRoot -ExpectedRoot $Root

if ($Clean -and $ImportedPackageBuildKey.Count -gt 0) {
    throw 'Clean cannot be combined with ImportedPackageBuildKey because cleaning would delete the transferred package artifacts.'
}

Assert-DockerEngineAvailable
New-Item -ItemType Directory -Force -Path $OutputRoot | Out-Null

if ($Clean) {
    Get-ChildItem -LiteralPath $OutputRoot -File -Filter '*.plabpkg' -ErrorAction SilentlyContinue | Remove-Item -Force
    Get-ChildItem -LiteralPath $OutputRoot -File -Filter '*.plabpkg.build-attestation.json' -ErrorAction SilentlyContinue | Remove-Item -Force
    foreach ($generatedFile in @(
        'package-index.json',
        'package-index.md',
        'SHA256SUMS.txt',
        'package-validation-summary.json',
        'package-validation-summary.md'
    )) {
        Remove-Item -LiteralPath (Join-Path $OutputRoot $generatedFile) -Force -ErrorAction SilentlyContinue
    }

    foreach ($generatedDirectory in @('stage', 'tmp')) {
        Remove-Item -LiteralPath (Join-Path $OutputRoot $generatedDirectory) -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$manifestValidationCommand = './scripts/package/Validate-ProtocolLabComponentManifests.ps1'
$manifestValidationOutput = & (Join-Path $PSScriptRoot 'Validate-ProtocolLabComponentManifests.ps1') -Root $Root 2>&1

$packageBuilds = @(
    [pscustomobject]@{ componentPath = 'implementations/kestrel-http1'; script = 'Build-KestrelHttp1Package.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/kestrel-http1'; script = 'Build-KestrelHttp1Package.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/kestrel-http2'; script = 'Build-KestrelHttp2Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/kestrel-http2-websocket'; script = 'Build-KestrelHttp2WebSocketPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/kestrel-http2-websocket'; script = 'Build-KestrelHttp2WebSocketPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/jetty-http2-websocket'; script = 'Build-JettyHttp2WebSocketPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/dotnet-sslstream-tls13'; script = 'Build-DotNetSslStreamTls13Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/go-tls13'; script = 'Build-GoTls13ImplementationPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-tls13'; script = 'Build-GoTls13ImplementationPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/rustls-tls13'; script = 'Build-RustlsTls13ImplementationPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/rustls-tls13'; script = 'Build-RustlsTls13ImplementationPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/rustls-tls13-early-data'; script = 'Build-RustlsTls13EarlyDataImplementationPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/rustls-tls13-early-data'; script = 'Build-RustlsTls13EarlyDataImplementationPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/s2n-tls13'; script = 'Build-S2nTls13Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/wolfssl-tls13'; script = 'Build-WolfsslTls13Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/go-tls13-mtls'; script = 'Build-GoTls13MtlsImplementationPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-tls13-mtls'; script = 'Build-GoTls13MtlsImplementationPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-tls13-chacha20'; script = 'Build-GoTls13Chacha20ImplementationPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-tls13-chacha20'; script = 'Build-GoTls13Chacha20ImplementationPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/openssl-tls13-key-update'; script = 'Build-OpenSslTls13KeyUpdateImplementationPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/openssl-tls13-key-update'; script = 'Build-OpenSslTls13KeyUpdateImplementationPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/openssl-s-server'; script = 'Build-OpenSslSServerPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/gnutls-serv'; script = 'Build-GnuTlsServPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/go-tls12'; script = 'Build-GoTls12ImplementationPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-tls12'; script = 'Build-GoTls12ImplementationPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-grpc-h2'; script = 'Build-GoGrpcH2ImplementationPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-grpc-h2'; script = 'Build-GoGrpcH2ImplementationPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-dns-dot'; script = 'Build-GoDnsDotPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-dns-dot'; script = 'Build-GoDnsDotPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-dns-doh2'; script = 'Build-GoDnsDoh2Package.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-dns-doh2'; script = 'Build-GoDnsDoh2Package.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-dns-doh3'; script = 'Build-GoDnsDoh3Package.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-dns-doh3'; script = 'Build-GoDnsDoh3Package.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-http1-websocket'; script = 'Build-GoHttp1WebSocketImplementationPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-http1-websocket'; script = 'Build-GoHttp1WebSocketImplementationPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-http1-websocket-tls'; script = 'Build-GoHttp1WebSocketTlsImplementationPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-http1-websocket-tls'; script = 'Build-GoHttp1WebSocketTlsImplementationPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-nethttp-http1'; script = 'Build-GoNetHttpHttp1Package.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-nethttp-http1'; script = 'Build-GoNetHttpHttp1Package.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-nethttp-http2'; script = 'Build-GoNetHttpHttp2Package.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-nethttp-http2'; script = 'Build-GoNetHttpHttp2Package.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/grpc-cpp'; script = 'Build-GrpcCppPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/grpc-dotnet'; script = 'Build-GrpcDotNetPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/grpc-java-netty'; script = 'Build-GrpcJavaNettyPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/grpc-js'; script = 'Build-GrpcJsPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/websocat-http1-websocket'; script = 'Build-WebsocatHttp1WebSocketPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/node-ws-websocket'; script = 'Build-NodeWsWebSocketPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/node-http1'; script = 'Build-NodeHttp1Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/node-http2'; script = 'Build-NodeHttp2Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/jetty-http-origin'; script = 'Build-JettyHttpOriginPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/jetty-websocket'; script = 'Build-JettyWebSocketPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/uwebsockets-websocket'; script = 'Build-UWebSocketsWebSocketPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/go-dns-doq'; script = 'Build-GoDnsDoqPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-dns-doq'; script = 'Build-GoDnsDoqPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/bind9-dot'; script = 'Build-Bind9DotPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/bind9-dot-resolver'; script = 'Build-Bind9DotResolverPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/bind9-doh2'; script = 'Build-Bind9Doh2Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/unbound-doh2-resolver'; script = 'Build-UnboundDoh2ResolverPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/knot-resolver-secure-dns-resolver'; script = 'Build-KnotResolverSecureDnsResolverPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/bind9-classic-authority'; script = 'Build-Bind9ClassicAuthorityPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/technitium-classic-authority'; script = 'Build-TechnitiumClassicAuthorityPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/go-dns-classic-authority'; script = 'Build-GoDnsClassicAuthorityPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'implementations/go-dns-classic-authority'; script = 'Build-GoDnsClassicAuthorityPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'implementations/kestrel-http3'; script = 'Build-KestrelHttp3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/caddy-http1'; script = 'Build-CaddyHttp1Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/caddy-http2'; script = 'Build-CaddyHttp2Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/caddy-http3'; script = 'Build-CaddyHttp3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/nginx-http1'; script = 'Build-NginxHttp1Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/nginx-http2'; script = 'Build-NginxHttp2Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/haproxy-http-gateway'; script = 'Build-HaproxyHttpGatewayPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/nghttpx-rfc9220-gateway'; script = 'Build-NghttpxRfc9220GatewayPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/h2o-http3'; script = 'Build-H2oHttp3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/apache-http1'; script = 'Build-ApacheHttp1Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/apache-http2'; script = 'Build-ApacheHttp2Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/nginx-http3'; script = 'Build-NginxHttp3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/quic-go-http3'; script = 'Build-QuicGoHttp3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/quic-go-raw'; script = 'Build-QuicGoRawPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/quinn-raw'; script = 'Build-QuinnRawPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/rust-hyper-origin'; script = 'Build-RustHyperOriginPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/s2n-quic-raw'; script = 'Build-S2nQuicRawPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/picoquic-raw'; script = 'Build-PicoquicRawPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/aioquic-raw'; script = 'Build-AioquicRawPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/quiche-raw'; script = 'Build-QuicheRawPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/aioquic-http3'; script = 'Build-AioquicHttp3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/webtransport-go'; script = 'Build-WebtransportGoPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/aioquic-webtransport'; script = 'Build-AioquicWebtransportPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/masque-go-connect-udp'; script = 'Build-MasqueGoConnectUdpPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/envoy-connect-udp'; script = 'Build-EnvoyConnectUdpPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/quiche-http3'; script = 'Build-QuicheHttp3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/ngtcp2-http3'; script = 'Build-Ngtcp2Http3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/lsquic-http3'; script = 'Build-LsquicHttp3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/neqo-http3'; script = 'Build-NeqoHttp3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'implementations/xquic-http3'; script = 'Build-XquicHttp3Package.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'executors/curl-http3-client'; script = 'Build-CurlHttp3ClientPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'executors/xquic-http3-client'; script = 'Build-XquicHttp3ClientPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'executors/go-http1-executor'; script = 'Build-GoHttp1ExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-http1-executor'; script = 'Build-GoHttp1ExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-http2-executor'; script = 'Build-GoHttp2ExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-http2-executor'; script = 'Build-GoHttp2ExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-http2-websocket-executor'; script = 'Build-GoHttp2WebSocketExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-http2-websocket-executor'; script = 'Build-GoHttp2WebSocketExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-webtransport-executor'; script = 'Build-GoWebtransportExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-webtransport-executor'; script = 'Build-GoWebtransportExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-masque-connect-udp-executor'; script = 'Build-GoMasqueConnectUdpExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-masque-connect-udp-executor'; script = 'Build-GoMasqueConnectUdpExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-tls13-executor'; script = 'Build-GoTls13ExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-tls13-executor'; script = 'Build-GoTls13ExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-tls13-mtls-executor'; script = 'Build-GoTls13MtlsExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-tls13-mtls-executor'; script = 'Build-GoTls13MtlsExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-utls-tls13-chacha20-executor'; script = 'Build-GoUtlsTls13Chacha20ExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-utls-tls13-chacha20-executor'; script = 'Build-GoUtlsTls13Chacha20ExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/openssl-tls13-key-update-executor'; script = 'Build-OpenSslTls13KeyUpdateExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/openssl-tls13-key-update-executor'; script = 'Build-OpenSslTls13KeyUpdateExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-tls12-executor'; script = 'Build-GoTls12ExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-tls12-executor'; script = 'Build-GoTls12ExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-grpc-h2-executor'; script = 'Build-GoGrpcH2ExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-grpc-h2-executor'; script = 'Build-GoGrpcH2ExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-dot-executor'; script = 'Build-GoDnsDotExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-dot-executor'; script = 'Build-GoDnsDotExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-doh2-executor'; script = 'Build-GoDnsDoh2ExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-doh2-executor'; script = 'Build-GoDnsDoh2ExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-doh3-executor'; script = 'Build-GoDnsDoh3ExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-doh3-executor'; script = 'Build-GoDnsDoh3ExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-http1-websocket-executor'; script = 'Build-GoHttp1WebSocketExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-http1-websocket-executor'; script = 'Build-GoHttp1WebSocketExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-http1-websocket-tls-executor'; script = 'Build-GoHttp1WebSocketTlsExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-http1-websocket-tls-executor'; script = 'Build-GoHttp1WebSocketTlsExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/rustls-tls13-early-data-executor'; script = 'Build-RustlsTls13EarlyDataExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/rustls-tls13-early-data-executor'; script = 'Build-RustlsTls13EarlyDataExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-doq-executor'; script = 'Build-GoDnsDoqExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-doq-executor'; script = 'Build-GoDnsDoqExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-udp-executor'; script = 'Build-GoDnsUdpExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-udp-executor'; script = 'Build-GoDnsUdpExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-tcp-executor'; script = 'Build-GoDnsTcpExecutorPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/go-dns-tcp-executor'; script = 'Build-GoDnsTcpExecutorPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'scenarios/http1-performance'; script = 'Build-Http1PerformanceScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/http2-performance'; script = 'Build-Http2PerformanceScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/http2-websocket-performance'; script = 'Build-Http2WebSocketScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/tls13-handshake-performance'; script = 'Build-Tls13HandshakePerformanceScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/grpc-h2-performance'; script = 'Build-GrpcH2PerformanceScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/dns-dot-performance'; script = 'Build-DnsDotPerformanceScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/dns-doh2-performance'; script = 'Build-DnsDoh2PerformanceScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/dns-doh3-performance'; script = 'Build-DnsDoh3PerformanceScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/http1-websocket-cleartext-performance'; script = 'Build-Http1WebSocketCleartextScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/http1-websocket-tls-performance'; script = 'Build-Http1WebSocketTlsScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/dns-doq-performance'; script = 'Build-DnsDoqPerformanceScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/dns-classic-calibration'; script = 'Build-DnsClassicCalibrationScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'executors/h3spec-http3-qpack'; script = 'Build-H3SpecHttp3QpackPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/h3spec-http3-qpack'; script = 'Build-H3SpecHttp3QpackScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/http3-peer-characterization'; script = 'Build-Http3PeerCharacterizationScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'executors/aioquic-rfc9220-websocket'; script = 'Build-AioquicRfc9220WebSocketPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/aioquic-rfc9220-websocket'; script = 'Build-AioquicRfc9220WebSocketScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'executors/quic-go-raw-load'; script = 'Build-QuicGoRawLoadPackage.ps1'; arguments = @('win-x64') },
    [pscustomobject]@{ componentPath = 'executors/quic-go-raw-load'; script = 'Build-QuicGoRawLoadPackage.ps1'; arguments = @('linux-x64') },
    [pscustomobject]@{ componentPath = 'scenarios/raw-quic-transport'; script = 'Build-RawQuicScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/webtransport-performance'; script = 'Build-WebtransportScenarioPackage.ps1'; arguments = @() },
    [pscustomobject]@{ componentPath = 'scenarios/masque-connect-udp-performance'; script = 'Build-MasqueConnectUdpScenarioPackage.ps1'; arguments = @() }
)

$manifestRoots = @(
    Get-ChildItem -LiteralPath @(
        (Join-Path $Root 'implementations'),
        (Join-Path $Root 'executors'),
        (Join-Path $Root 'scenarios')
    ) -Recurse -File -Filter 'protocol-lab-package.json' |
        ForEach-Object { Get-RelativePath -BasePath $Root -Path $_.Directory.FullName } |
        Sort-Object -Unique
)
$builderRoots = @($packageBuilds | ForEach-Object { $_.componentPath } | Sort-Object -Unique)
$missingBuilderRoots = @(
    $manifestRoots | Where-Object { $_ -notin $builderRoots }
)
if ($missingBuilderRoots.Count -gt 0) {
    throw "Full package builder has no build entry for manifest root(s): $($missingBuilderRoots -join ', ')"
}

$packageBuildsByKey = @{}
foreach ($build in $packageBuilds) {
    $buildKey = Get-PackageBuildKey -Build $build
    if ($packageBuildsByKey.ContainsKey($buildKey)) {
        throw "Duplicate package build key '$buildKey'."
    }

    $packageBuildsByKey[$buildKey] = $build
}

$importedBuildKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($buildKey in $ImportedPackageBuildKey) {
    if (-not $packageBuildsByKey.ContainsKey($buildKey)) {
        throw "Imported package build key was not found: '$buildKey'."
    }

    [void]$importedBuildKeys.Add($buildKey)
}

$builderResults = [System.Collections.Generic.List[object]]::new()
$builtArtifacts = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
$importedArtifactPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

if ($importedBuildKeys.Count -gt 0) {
    $currentCommit = (& git -C $Root rev-parse HEAD).Trim()
    $matchedImportedBuildKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($artifact in @(Get-ChildItem -LiteralPath $OutputRoot -File -Filter '*.plabpkg' | Sort-Object Name)) {
        $attestationPath = "$($artifact.FullName).build-attestation.json"
        if (-not (Test-Path -LiteralPath $attestationPath -PathType Leaf)) {
            throw "$($artifact.Name): imported package is missing build attestation '$attestationPath'."
        }

        $attestation = Get-Content -LiteralPath $attestationPath -Raw | ConvertFrom-Json
        if (-not [string]::Equals([string]$attestation.source.commitSha, $currentCommit, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "$($artifact.Name): imported package commit '$($attestation.source.commitSha)' does not match aggregation commit '$currentCommit'."
        }

        $actualHash = (Get-FileHash -LiteralPath $artifact.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        if (-not [string]::Equals([string]$attestation.package.sha256, $actualHash, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "$($artifact.Name): imported package hash does not match its build attestation."
        }

        $candidateBuilds = @(
            $packageBuilds | Where-Object {
                [string]::Equals([string]$_.componentPath, [string]$attestation.source.componentPath, [System.StringComparison]::OrdinalIgnoreCase)
            }
        )
        if ($candidateBuilds.Count -gt 1) {
            $candidateBuilds = @(
                $candidateBuilds | Where-Object {
                    (ConvertTo-StringArray -Value $_.arguments) -contains [string]$attestation.build.runtimeIdentifier
                }
            )
        }

        if ($candidateBuilds.Count -ne 1) {
            throw "$($artifact.Name): imported package could not be associated with exactly one package build."
        }

        $matchingBuild = $candidateBuilds[0]
        $matchingBuildKey = Get-PackageBuildKey -Build $matchingBuild
        if (-not $importedBuildKeys.Contains($matchingBuildKey)) {
            throw "$($artifact.Name): imported artifact maps to unrequested build '$matchingBuildKey'."
        }

        $attestation.package.materializationPath = [System.IO.Path]::GetFullPath($artifact.FullName)
        $attestation.package.buildAttestationPath = [System.IO.Path]::GetFullPath($attestationPath)
        $attestation | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $attestationPath -Encoding utf8NoBOM

        [void]$builtArtifacts.Add($artifact)
        [void]$importedArtifactPaths.Add($artifact.FullName)
        [void]$matchedImportedBuildKeys.Add($matchingBuildKey)
        [void]$builderResults.Add([pscustomobject]@{
            componentPath = $matchingBuild.componentPath
            script = $matchingBuild.script
            arguments = ConvertTo-StringArray -Value $matchingBuild.arguments
            artifacts = @($artifact.Name)
            status = 'passed'
        })
    }

    foreach ($buildKey in $importedBuildKeys) {
        if (-not $matchedImportedBuildKeys.Contains($buildKey)) {
            throw "No transferred package artifact matched imported build '$buildKey'."
        }
    }
}

foreach ($build in $packageBuilds) {
    $buildKey = Get-PackageBuildKey -Build $build
    if ($importedBuildKeys.Contains($buildKey)) {
        continue
    }

    $scriptPath = Join-Path $PSScriptRoot $build.script
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        throw "Package build script not found: $scriptPath"
    }

    $startTime = (Get-Date).ToUniversalTime().AddSeconds(-2)
    $argumentList = @($build.arguments)
    $namedArguments = @{
        Root = $Root
        OutputRoot = $OutputRoot
    }

    # A single-host catalog build still needs the other platform's release binary.
    if ($build.componentPath -eq 'implementations/rustls-tls13' -and $importedBuildKeys.Count -eq 0) {
        $namedArguments.AllowCrossCompile = $true
    }

    & $scriptPath @argumentList @namedArguments
    if ($LASTEXITCODE -is [int] -and $LASTEXITCODE -ne 0) {
        throw "$($build.script) failed with exit code $LASTEXITCODE."
    }

    $artifacts = @(
        Get-ChildItem -LiteralPath $OutputRoot -File -Filter '*.plabpkg' |
            Where-Object { $_.LastWriteTimeUtc -ge $startTime -and -not $importedArtifactPaths.Contains($_.FullName) } |
            Sort-Object FullName
    )

    if ($artifacts.Count -eq 0) {
        throw "$($build.script) did not produce or update a .plabpkg artifact."
    }

    foreach ($artifact in $artifacts) {
        [void]$builtArtifacts.Add($artifact)
    }

    [void]$builderResults.Add([pscustomobject]@{
        componentPath = $build.componentPath
        script = $build.script
        arguments = ConvertTo-StringArray -Value $build.arguments
        artifacts = @($artifacts | ForEach-Object { $_.Name })
        status = 'passed'
    })
}

$uniqueBuiltArtifacts = @(
    $builtArtifacts |
        Sort-Object FullName -Unique |
        Sort-Object Name
)

$packageInspections = [System.Collections.Generic.List[object]]::new()
foreach ($artifact in $uniqueBuiltArtifacts) {
    $matchingBuild = $builderResults |
        Where-Object { $_.artifacts -contains $artifact.Name } |
        Select-Object -First 1
    [void]$packageInspections.Add((Get-PackageArtifactInspection -Artifact $artifact -Root $Root -OutputRoot $OutputRoot -Build $matchingBuild))
}

$attestationFiles = @(Get-ChildItem -LiteralPath $OutputRoot -File -Filter '*.plabpkg.build-attestation.json' | Sort-Object Name)
if ($attestationFiles.Count -ne $packageInspections.Count) {
    throw "Build attestation count $($attestationFiles.Count) does not match package count $($packageInspections.Count)."
}

$commit = $null
try {
    $commit = (& git -C $Root rev-parse HEAD).Trim()
}
catch {
    $commit = $null
}

$generatedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
$index = [ordered]@{
    schemaVersion = 'protocol-lab-package-index-v1'
    generatedAtUtc = $generatedAtUtc
    repository = [ordered]@{
        root = $Root
        commit = $commit
    }
    artifactRootPath = Get-RelativePath -BasePath $Root -Path $OutputRoot
    packageCount = $packageInspections.Count
    packages = @($packageInspections | Sort-Object packageId, packageVersion, artifactName)
}

$summary = [ordered]@{
    schemaVersion = 'protocol-lab-package-validation-summary-v1'
    generatedAtUtc = $generatedAtUtc
    manifestValidation = [ordered]@{
        command = $manifestValidationCommand
        status = 'passed'
        output = @($manifestValidationOutput | ForEach-Object { [string]$_ })
    }
    archiveInspection = [ordered]@{
        status = 'passed'
        artifactCount = $packageInspections.Count
        requiredRootEntries = @('protocol-lab-package.json', 'protocol-lab.internal.json')
        artifacts = @(
            $packageInspections | ForEach-Object {
                [ordered]@{
                    artifactName = $_.artifactName
                    packageId = $_.packageId
                    packageVersion = $_.packageVersion
                    hasPublicManifest = $_.archiveInspection.hasPublicManifest
                    hasInternalManifest = $_.archiveInspection.hasInternalManifest
                    entryCount = $_.archiveInspection.entryCount
                    status = 'passed'
                }
            }
        )
    }
    buildAttestationValidation = [ordered]@{
        status = 'passed'
        packageCount = $packageInspections.Count
        attestationCount = $attestationFiles.Count
        requireParityEligible = $true
        artifacts = @(
            $packageInspections | ForEach-Object {
                [ordered]@{
                    packageArtifactName = $_.artifactName
                    attestationArtifactName = $_.buildAttestation.artifactName
                    attestationSha256 = $_.buildAttestation.sha256
                    parityEligible = $_.buildAttestation.parityEligible
                    sourceCommitSha = $_.buildAttestation.sourceCommitSha
                    status = $_.buildAttestation.status
                }
            }
        )
    }
    builders = @($builderResults)
}

$indexJsonPath = Join-Path $OutputRoot 'package-index.json'
$indexMarkdownPath = Join-Path $OutputRoot 'package-index.md'
$sha256ManifestPath = Join-Path $OutputRoot 'SHA256SUMS.txt'
$summaryJsonPath = Join-Path $OutputRoot 'package-validation-summary.json'
$summaryMarkdownPath = Join-Path $OutputRoot 'package-validation-summary.md'

$index | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $indexJsonPath -Encoding utf8
Write-PackageIndexMarkdown -Path $indexMarkdownPath -Index $index
@($index.packages | ForEach-Object { "$($_.sha256)  $($_.artifactName)" }) |
    Set-Content -LiteralPath $sha256ManifestPath -Encoding utf8
$summary | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $summaryJsonPath -Encoding utf8
Write-ValidationSummaryMarkdown -Path $summaryMarkdownPath -Summary $summary

Write-Host "Built $($index.packageCount) ProtocolLab component package artifact(s)."
Write-Host "Package index: $indexJsonPath"
Write-Host "Package index markdown: $indexMarkdownPath"
Write-Host "SHA-256 manifest: $sha256ManifestPath"
Write-Host "Validation summary: $summaryJsonPath"
