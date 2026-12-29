# ProtocolLab Components Docs

This documentation supports the component package repository.

## Start Here

- [Public repository checks and non-production keys](public-boundary.md) explains the guard and test credentials.

- [Third-party package consumption](third-party-package-consumption.md) gives
  the shortest verified path to build, inspect, attest, and pin a package.
- [Package scripts](../scripts/package/README.md) documents individual and
  full-catalog builders, prerequisites, and generated evidence.
- [Root README](../README.md) explains repository ownership and package
  boundaries.
- [Releases](https://github.com/incursa/protocol-lab-components/releases) is
  the authoritative public distribution surface. If it is empty, build from
  source; workflow artifacts are not releases.

## Repository Surfaces

- [Root README](../README.md) explains the monorepo boundary, package layout,
  and current component packages.
- [Package scripts](../scripts/package/README.md) explain shared validation and
  packaging behavior.
- [Package coverage matrix](package-coverage-matrix.md) records implementation
  and executor package coverage against visible ProtocolLab comparison lanes.
- [Implementation diversity wishlist](implementation-diversity-wishlist.md)
  defines the staged wrapper and thin-adapter backlog for HTTP, TLS, secure DNS,
  gRPC, and WebSocket implementations, including real-lab proof requirements.
- [Implementation coverage backfill wishlist](implementation-coverage-backfill-wishlist.md)
  defines the next cross-protocol program: QUIC and HTTP/3 catalog backfill,
  secure-DNS transport breadth, additional HTTP/TLS/gRPC/WebSocket ecosystems,
  WebTransport and MASQUE coverage, decision-ready evidence, and the public
  explanation required to make that evidence understandable.
- [Implementation coverage baseline](implementation-coverage-baseline.json)
  reconciles every local implementation package and decision directory with
  the QUIC/HTTP3 inventory, cited live-evidence state, and the public catalog
  snapshot. Validate it with
  `pwsh ./scripts/package/Test-ImplementationCoverageBaseline.ps1`. Pass `-CatalogPath` to also
  compare a directory of Markdown catalog entries.
- [Raw QUIC interop-image feasibility](raw-quic-interop-image-feasibility-2026-07-16.md)
  records exact compatibility decisions where an upstream interop binary does
  not expose the canonical raw ALPN and stream contract.
- [TLS endpoint/tool feasibility](tls-endpoint-tool-feasibility.md) records the
  exact OpenSSL and GnuTLS wrapper boundary plus the repository-backed rustls
  and s2n-tls no-package decisions.
- [Contributor agreement automation](contributor-agreement-automation.md)
  records the owner setup required for the CLA workflow.
- [QUIC and HTTP/3 inventory](quic-http3-implementation-inventory.json) lists
  upstream sources and distinguishes external implementations from local packages.

## Manifest Names

Active package metadata lives in component-local `protocol-lab-package.json`
files. Local execution metadata lives in paired `protocol-lab.internal.json`
files when a component has runnable payloads.

Do not add new documentation that treats `package.protocol-lab.json` as the
active component manifest name.
