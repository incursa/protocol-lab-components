# h3spec HTTP/3 and QPACK Executor

This component packages an h3spec-based ProtocolLab test executor for bounded HTTP/3 and QPACK conformance triage. It wraps h3spec v0.1.13 and emits structured JSON/Markdown artifacts using the package-local parser.

The executor does not start the target server. A controller or local operator must provide the HTTP/3 endpoint.

## Package

- Package ID: `org.protocol-lab.components.executor.h3spec-http3-qpack`
- Package version: `0.1.8`
- Executor ID: `h3spec-http3-qpack`
- Tool: h3spec `v0.1.13`
- Default wrapper image: `ubuntu:24.04`

## Targets and certificate validation

Both wrappers default to `localhost:4433`. h3spec uses the host for TLS SNI, so prefer
`localhost` over an IP literal. Explicit IP targets remain supported as inputs.
PowerShell with `-AcquireH3Spec` routes loopback through the Docker host alias.

For self-signed development certificates, the wrappers add `--no-validate` for
`localhost`, `127.0.0.1`, and `::1` (also accepted as `[::1]`). Other hosts
use strict validation by default.

| Validation | Bash | PowerShell |
| --- | --- | --- |
| Require a trusted certificate | `--validate` or `H3SPEC_NO_VALIDATE=false` | `-NoValidateCertificate:$false` |
| Skip certificate checks | `--no-validate` or `H3SPEC_NO_VALIDATE=true` | `-NoValidateCertificate` |

Bash accepts `--host` and `--port` over `H3SPEC_HOST` and `H3SPEC_PORT`.
A positional URL overrides `PLAB_TARGET_BASE_URL`, and either URL supplies both
host and port. Validation flags override the environment. Use
`H3SPEC_PLAN_ONLY=true` or `--plan-only` to inspect the command without running h3spec.

```bash
H3SPEC_PLAN_ONLY=true bash ./executors/h3spec-http3-qpack/execute.sh --validate https://localhost:8443
```

## Local Commands

Validate component manifests from the repository root:

```powershell
pwsh ./scripts/package/Validate-ProtocolLabComponentManifests.ps1
```

Run a package-local plan-only smoke:

```powershell
pwsh ./executors/h3spec-http3-qpack/execute.ps1 -PlanOnly
pwsh -NoProfile -File ./scripts/Test-H3SpecTargets.ps1
```

Acquire h3spec into the component-local artifact cache:

```powershell
pwsh ./executors/h3spec-http3-qpack/Install-H3SpecTool.ps1
```

Run against a live local HTTP/3 server:

```powershell
pwsh ./executors/h3spec-http3-qpack/execute.ps1 -Mode full -AcquireH3Spec -HostName localhost -Port 4433
```

Run a focused HTTP/3 subset:

```powershell
pwsh ./executors/h3spec-http3-qpack/execute.ps1 -Mode focused -Match "HTTP/3 4.1" -AcquireH3Spec -HostName localhost -Port 4433
```

Run the QPACK-focused subset:

```powershell
pwsh ./executors/h3spec-http3-qpack/execute.ps1 -Mode qpack -AcquireH3Spec -HostName localhost -Port 4433
```

The bash wrapper accepts equivalent flags:

```bash
bash ./executors/h3spec-http3-qpack/execute.sh --mode full --acquire-h3spec --host localhost --port 4433
bash ./executors/h3spec-http3-qpack/execute.sh --mode focused --match "HTTP/3 4.1" --acquire-h3spec --host localhost --port 4433
bash ./executors/h3spec-http3-qpack/execute.sh --mode qpack --acquire-h3spec --host localhost --port 4433
```

Build the package artifact:

```powershell
pwsh ./scripts/package/Build-H3SpecHttp3QpackPackage.ps1
```

The package artifact is written under `artifacts/packages/`.

## Evidence Notes

Filtered h3spec runs that select no cases are classified as tooling evidence only. They are not conformance evidence. Live runs should preserve `h3spec-metadata.json`, `h3spec-results.json`, `h3spec-report.md`, stdout, and stderr together.

`h3spec-results.json` preserves `selectedCases`, `passedCases`, `failedCases`, `skippedCases`, `selectionStatus`, `skipStatus`, `classification`, and `reportPath`. A run with zero parsed cases and a nonzero h3spec exit code is classified as `tooling-failure`; a zero-case successful focused selector is classified as `no-selected-cases`.
