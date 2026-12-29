# Independent peer fixtures for Evidence Report v1

These synthetic inputs exercise offline validation. They contain no live run
results, performance measurements, environment identifiers or transcripts.
The lock records component provenance for report consumers. It does not
define a public report schema.

- Raw QUIC uses quic-go against quiche for a single bidirectional 1 KiB
  echo. The scenario revision hashes the packaged
  `scenarios/quic/transport/latency-echo-1kb.yaml` definition.
- HTTP/3 uses curl against Caddy for `GET /status` with status 200 and no
  fallback. The local revision hashes the Caddy implementation entry YAML
  that declares this endpoint. The Caddy package also pins the response rule.

From a clean Linux checkout with Git and PowerShell 7, run

```powershell
pwsh -NoProfile -File ./scripts/package/Test-IndependentPeerEvidence.ps1
```

The check builds the raw scenario pack and both HTTP/3 packages twice,
validates their attestations and compares the resulting JSON byte for byte
apart from the final newline. Each `sha256` covers the complete package ZIP.
The raw peers use component closure digests covering source, manifests,
fixtures and build inputs. Their native binaries require additional build
dependencies and are outside this offline check.

For an intentional input change, review the generated
`artifacts/packages/independent-peers/candidate.json` against
`evidence.lock.json` before updating the lock. Verify each changed package
identity and scenario declaration. The check never updates tracked pins.
