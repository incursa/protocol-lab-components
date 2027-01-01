# Select component packages by platform

A full build can produce different archives for Windows and Linux under the
same package ID and version. Use a separate view for each target when testing
a build. Keep the full index, native archives and their original attestation
files together in a trusted source directory.

```powershell
$source = Join-Path (Get-Location) 'artifacts/packages'
$output = Join-Path (Get-Location) 'artifacts/platform-views'
./scripts/package/New-ProtocolLabPlatformViews.ps1 `
  -IndexPath (Join-Path $source 'package-index.json') `
  -OutputRoot $output
```

Choose a new output directory outside the source directory. The command checks
the entire input before exposing the two views. It refuses to replace existing
output. It writes `linux-x64/package-index.json`, `win-x64/package-index.json`
and a root `SHA256SUMS.txt` with both view digests. It never copies or rewrites
packages or sidecars.

## Use the indexes from package production

Select a trusted, successful package-production run for the intended commit.
Download `protocol-lab-component-packages` into `$source` and
`protocol-lab-platform-views` into `$output` from that same run. This keeps
the original package layout intact. Check the commit and compare the following
SHA-256 values with the job summary before selecting a view.

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath @(
    (Join-Path $source 'package-index.json')
    (Join-Path $output 'linux-x64/package-index.json')
    (Join-Path $output 'win-x64/package-index.json')
) | Format-List Path, Hash
```

Stop if any digest differs. Use the chosen view's digest from the trusted
summary as the input pin when staging packages. The checksum file supports
offline transfer checks with `sha256sum -c SHA256SUMS.txt` from the views
directory. A checksum file downloaded alongside a view cannot establish its
origin. Rebuilds can have identical native bytes but different attestation
digests, so keep each run's views with its own sidecars.

## Resolve a view

Each `protocol-lab-platform-view-v1` document records `platform`,
`sourceCommitSha`, `packageCount` and a `packages` array ordered by the ordinal
`packageId@packageVersion` key. Resolve `artifactName` and
`buildAttestation.artifactName` relative to the **original full index**
directory. Verify both digests against a trusted view before using those
bytes. Retain the full index and its digest with the run evidence.

The execution environments inside `protocol-lab.internal.json` determine
membership. Windows x64 maps to `win-x64`. A package declaring both targets
appears in both views with the same digest. Each row retains the declared
targets as an array of canonical `runtimeIdentifiers`. A package name, a
build host or a `portable` build label cannot establish runtime support.
Missing entrypoints, unsupported targets, conflicting index claims, duplicate
platform declarations and duplicate coordinates within a view fail validation.

A declared environment is a candidate for execution. Check runtime dependencies
such as Docker and run the selected component before claiming compatibility.

## Verify a relocated build

For a downloaded build, supply the original attestation SHA-256 from a trusted
index. The verifier checks the package and sidecar filenames, native digest,
immutable identity, clean source state and embedded provenance. Without the
digest option, the original materialization path must still match.

```powershell
$view = Get-Content (Join-Path $output 'win-x64/package-index.json') -Raw | ConvertFrom-Json
foreach ($row in $view.packages) {
    ./scripts/package/Test-ProtocolLabPackageBuildAttestation.ps1 `
      -PackagePath (Join-Path $source $row.artifactName) `
      -AttestationPath (Join-Path $source $row.buildAttestation.artifactName) `
      -ExpectedAttestationSha256 $row.buildAttestation.sha256 `
      -RequireParityEligible
}
```

A matching digest binds bytes to the selected index. Establish the origin
of that index separately. Never rewrite a downloaded attestation to match
its new location.

## Keep validation separate from release

Use a fresh isolated test feed for **each build run and platform** if a
registry is needed. Different runs can produce different digests even on
the same platform. Never combine the two views in one feed or replace a
previous run's bytes. Pin each run plan to the selected native ID, version
and SHA-256.

[ADR 0001](adr/0001-component-aware-package-releases.md) permits only one
digest per package ID and version in a release registry. These views grant
no release authority. A release needs reviewed intent and registry preflight.
A different payload requires a new approved version. A multi-platform
archive can carry both binaries under one identity if its build recipe
declares both entrypoints. That is a separate package change. The view
command never merges payloads, generates versions or publishes anything.
