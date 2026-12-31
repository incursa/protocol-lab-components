# Package Scripts

Shared package scripts live here so component directories do not drift into one-off release behavior.

Expected script responsibilities:

- validate `protocol-lab-package.json` and `protocol-lab.internal.json` files
- build implementation and test-executor payloads
- stage package artifacts under `artifacts/packages/`
- preserve each package's independent `packageId` and `packageVersion`
- emit public and internal manifest files alongside generated package artifacts

Component-specific build steps may live beside the component, but shared packaging behavior should be implemented here.

## Package Builders

For a first package build that does not require Docker, follow the
[five-minute source verification](../../docs/third-party-package-consumption.md#five-minute-source-verification).

The full catalog requires PowerShell 7, Git, Docker Engine, .NET 10, Go,
Node.js, and Rust (`cargo` and `rustc`). Docker must be running, not merely
installed. Individual component builders can require fewer tools; consult the
component's `protocol-lab.internal.json`, toolchain metadata, and README.

Use the full package build orchestrator for CI artifacts and release handoff:

```powershell
pwsh ./scripts/package/Build-AllProtocolLabComponentPackages.ps1 -Clean
```

The orchestrator validates all component manifests, builds every packageable
component wrapper, inspects each archive for the required public/internal
manifest split, and writes these outputs under `artifacts/packages/`:

- `.plabpkg` files for each package artifact
- `.plabpkg.build-attestation.json` files for each package artifact
- `package-index.json`
- `package-index.md`
- `SHA256SUMS.txt`
- `package-validation-summary.json`
- `package-validation-summary.md`

Package production fails unless every package has exactly one valid,
parity-eligible clean-source build attestation. The package index and validation
summary record each attestation artifact, its SHA-256, and source commit.

The package-production workflow builds and tests the `rustls-tls13` `win-x64` package
on Windows, transfers that package and attestation to the Ubuntu aggregation
job, and builds and tests `linux-x64` natively on Linux. The aggregator
uses `-ImportedPackageBuildKey` to verify the transferred artifact belongs to
the same commit, rebase its local attestation paths, and include it in the same
index, checksum manifest, and validation summary as every other package.

The Rustls full-handshake wrapper requires a matching host by default. A full
catalog build without imports passes `-AllowCrossCompile` so a single host can
produce both binaries. Cargo tests still run on the host toolchain.

Use the component-specific wrappers when iterating on one package:

```powershell
pwsh ./scripts/package/Build-KestrelHttp2Package.ps1
pwsh ./scripts/package/Build-CaddyHttp1Package.ps1
pwsh ./scripts/package/Build-CaddyHttp2Package.ps1
pwsh ./scripts/package/Build-CaddyHttp3Package.ps1
pwsh ./scripts/package/Build-NginxHttp1Package.ps1
pwsh ./scripts/package/Build-NginxHttp2Package.ps1
pwsh ./scripts/package/Build-ApacheHttp1Package.ps1
pwsh ./scripts/package/Build-ApacheHttp2Package.ps1
pwsh ./scripts/package/Build-GoHttp1ExecutorPackage.ps1
pwsh ./scripts/package/Build-GoTls13MtlsImplementationPackage.ps1
pwsh ./scripts/package/Build-GoTls13MtlsExecutorPackage.ps1
pwsh ./scripts/package/Build-GoTls12ImplementationPackage.ps1
pwsh ./scripts/package/Build-GoTls12ExecutorPackage.ps1
pwsh ./scripts/package/Build-OpenSslTls13KeyUpdateImplementationPackage.ps1
pwsh ./scripts/package/Build-OpenSslTls13KeyUpdateExecutorPackage.ps1
pwsh ./scripts/package/Build-GoHttp1WebSocketImplementationPackage.ps1
pwsh ./scripts/package/Build-GoHttp1WebSocketExecutorPackage.ps1
pwsh ./scripts/package/Build-Http1WebSocketCleartextScenarioPackage.ps1
pwsh ./scripts/package/Build-KestrelHttp3Package.ps1
pwsh ./scripts/package/Build-CurlHttp3ClientPackage.ps1
pwsh ./scripts/package/Build-H3SpecHttp3QpackPackage.ps1
pwsh ./scripts/package/Build-AioquicRfc9220WebSocketPackage.ps1
pwsh ./scripts/package/Build-AioquicHttp3Package.ps1
pwsh ./scripts/package/Build-QuicheHttp3Package.ps1
pwsh ./scripts/package/Build-Ngtcp2Http3Package.ps1
pwsh ./scripts/package/Build-AioquicRfc9220WebSocketScenarioPackage.ps1
pwsh ./scripts/package/Build-H3SpecHttp3QpackScenarioPackage.ps1
pwsh ./scripts/package/Build-Http3PeerCharacterizationScenarioPackage.ps1
pwsh ./scripts/package/Build-RawQuicScenarioPackage.ps1
pwsh ./scripts/package/Build-QuicGoRawLoadPackage.ps1
```

Exercise the extracted Windows three-package HTTP/1.1 cleartext WebSocket cell,
all five exact supported identities, every adjacent explicit unsupported
identity, and the unknown-ID exit path with:

```powershell
pwsh ./scripts/package/Test-Http1WebSocketThreePackageSmoke.ps1
```

Exercise the authority-locked TLS 1.3 mutual-authentication scenario with the
extracted scenario, executor, and target packages, including exact certificate
proof and explicit unsupported outcomes, with:

```powershell
pwsh ./scripts/package/Test-Tls13MtlsThreePackageSmoke.ps1
```

Exercise the authority-locked TLS 1.2 compatibility handshake with the
extracted scenario, executor, and target packages, including exact negotiation,
certificate, unsupported-ID, and unknown-ID gates, with:

```powershell
pwsh ./scripts/package/Test-Tls12ThreePackageSmoke.ps1
```

Exercise the authority-locked TLS 1.3 ChaCha20 full-handshake profile with the
extracted scenario, pinned uTLS executor, and independent Go `crypto/tls`
target packages. The smoke proves the exact one-suite ClientHello, X25519,
certificate identity, no session state or early data, explicit unsupported
outcomes, and the unknown-ID exit path:

```powershell
pwsh ./scripts/package/Test-Tls13Chacha20ThreePackageSmoke.ps1
```

Exercise the authority-locked TLS 1.3 KeyUpdate diagnostic with the extracted
scenario, OpenSSL executor, and independent OpenSSL target packages. The smoke
requires an actual `SSL_key_update(SSL_KEY_UPDATE_NOT_REQUESTED)` event,
bilateral message-callback observation, exact post-update payload proof,
Protocol Execution Result v2 schema conformance, explicit unsupported outcomes,
and no traffic-secret publication.

Pass `-PublicRoot` or set `PROTOCOL_LAB_ROOT` to a public contract checkout
containing the commit from the scenario pack's authority lock. Use Python
with `jsonschema` and `rfc3339-validator`. Each run uses a new evidence
directory under `artifacts/`. To keep a specific path, provide an unused
`-ArtifactRoot` in that directory.

```powershell
pwsh ./scripts/package/Test-OpenSslTls13KeyUpdateThreePackageSmoke.ps1 -PackageRoot ./artifacts/packages
```

Package production also runs the extracted Linux executables in an isolated
loopback container. The result must match the ID, version and SHA-256 of
each selected archive. A missing package version, an invalid digest, an
unsupported scenario and an unknown scenario each have distinct checks.

Exercise all six authority-locked HTTP/2 RFC 8441 identities with the
extracted scenario, raw Go HTTP/2 executor, and independent Kestrel target.
The smoke also proves all adjacent HTTP/1.1 and HTTP/3 WebSocket identities are
explicitly unsupported and rejects an unknown identity:

```powershell
pwsh ./scripts/package/Test-Http2WebSocketThreePackageSmoke.ps1
```

Exercise all six exact RFC 9220 WebSocket-over-HTTP/3 identities, including the
authority-locked three-frame fragmented binary diagnostic, with extracted
scenario, aioquic executor, and aioquic target packages:

```powershell
pwsh ./scripts/package/Test-AioquicRfc9220WebSocketThreePackageSmoke.ps1
```

Exercise materialized Apache HTTP/1.1 and HTTP/2 h2c target packages with the
matching extracted scenario and Go executor packages, retaining exact protocol,
payload, and no-fallback proof, with:

```powershell
pwsh ./scripts/package/Test-ApacheHttpImplementationPackages.ps1
```

The Apache HTTP/2 TLS/ALPN startup variant remains explicitly unavailable to
the current h2c-only Go executor and is not substituted into this smoke.

All wrappers call `Build-ProtocolLabComponentPackage.ps1`, which reads each component's `protocol-lab-package.json` and writes a `.plabpkg` under `artifacts/packages/`.
Compiled payload wrappers may stage a runtime-specific package before compression while preserving the same package manifest layout and artifact root.

The shared builder also writes `<package>.build-attestation.json` with the exact
source repository and commit, dirty state, build configuration, runtime/tool
versions, package identity, SHA-256, and materialization path. Clean source is
required by default. `-AllowDirtySource` exists only for diagnostic iteration;
such attestations set `parityEligible=false` and cannot support source/package
parity or publication.

The embedded `package-build-provenance.json` records the component ID, source
tree, build recipe and closure digests, build configuration, runtime and
package identity. The external attestation binds those inputs to the checkout,
artifact SHA-256 and original materialization path. Keep the attestation
beside the artifact. An archive alone cannot establish checkout parity.

Validate a retained artifact and its attestation with:

```powershell
pwsh ./scripts/package/Test-ProtocolLabPackageBuildAttestation.ps1 `
  -PackagePath <path-to.plabpkg> `
  -AttestationPath <path-to.plabpkg.build-attestation.json> `
  -RequireParityEligible
```

The shared builder writes entries in stable ordinal order with a fixed ZIP
timestamp and encoding. Check the archive builder and its immutable same-root
rebuild behavior with the following command.

```powershell
pwsh ./scripts/package/Test-ProtocolLabPackageReproducibility.ps1 `
  -ComponentPath implementations/kestrel-http2 `
  -BuildConfiguration Release `
  -RuntimeIdentifier win-x64
```

A stable ZIP layout still requires a reproducible payload. For compiled
components, build on two clean workers with matching toolchains. Retain each
worker's `package-index.json`, archives and sidecars together in a separate
directory. Compare all indexed variants of each selected package.

```powershell
./scripts/package/Compare-ProtocolLabPackageBuilds.ps1 `
  -ReferenceRoot ./artifacts/first -CandidateRoot ./artifacts/second `
  -PackageId org.protocol-lab.components.implementation.rustls-tls13
```

Omit `-PackageId` to compare complete indexes. The check requires matching
ID, version, runtime, file name and bytes for every selected variant. It
verifies each archive and sidecar against its own index, then checks the
embedded component provenance against the sidecar. Checkout revisions,
observation times and materialization paths can differ between builds.
A match establishes equal bytes for the compared inputs. Use the original
attestation check on each worker for source parity.

For GNU Windows binaries, omit the PE link timestamp. OpenSSL source builds
set a nonzero `SOURCE_DATE_EPOCH` for the embedded build date. The raw
aioquic builder scopes `PYTHONHASHSEED` to the packaging command so the
running peer uses normal Python randomization.

## Versioning Policy

Package versions come from each component's `protocol-lab-package.json`
`packageVersion` value. Build and CI scripts must not synthesize timestamp
versions by default. Timestamp, run-number, or prerelease version stamping can be
added later only as an explicit release policy change.

The package identity tuple is:

- `packageId`
- `packageVersion`
- package artifact SHA-256 hash

Once a package artifact is uploaded to a package inventory or controller, that
identity tuple is immutable. Changing package contents requires a new
`packageVersion`; rebuilding a previously uploaded `packageId` and
`packageVersion` with different bytes must be treated as a different local build
that is not a replacement for the uploaded artifact.

The shared builder enforces the same rule locally: it refuses to replace an
existing package path when the candidate SHA-256 differs. Use an empty output
root for an independent reproducibility experiment or increment the package
version for changed contents.
