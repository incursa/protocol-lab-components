# Public repository checks

Run `pwsh ./scripts/Test-PublicBoundary.ps1 -SelfTest` for the rule tests and
`pwsh ./scripts/Test-PublicBoundary.ps1` for the tracked working tree. CI runs
both. The scan checks file names and contents, including hidden files. It reports
rule names and locations without printing matching text.

Keep workstation, sibling checkout and run paths, worker names, private network
addresses, task tracker identifiers and credentials out of public files. Use
relative paths such as `artifacts/packages/` and pass local inputs at runtime.
The network rules cover RFC 1918, shared and link-local IPv4, and unique-local
and link-local IPv6. Loopback, wildcard listeners, RFC 5737 examples and
`2001:db8::/32` documentation addresses are permitted. Use reserved names under
`.test` for test peers. New organization repository references require review
and an explicit public allowlist entry. For unqualified references, the guard
compares whole hyphenated tokens with reviewed SHA-256 digests after converting
them to lowercase UTF-8. Pattern checks cannot establish repository
visibility or detect every encoded or opaque secret.

## Non-production keys

Every file in [the SHA-256 inventory](test-keys.sha256) is public test material.
Anyone can impersonate these peers. Never reuse these keys for production,
signing, or access control, and never install their roots in a system trust store.
Keep test listeners and any management interfaces isolated.

The packages deliberately share test identities to exercise the same certificate
and protocol checks across implementations. The leaf names below are relative
to `plab.test`.

| Name | Test use |
| --- | --- |
| client | Mutual TLS executor only |
| tls | TLS handshake, record, early-data and key-update targets |
| dns | Secure DNS authorities and resolvers |
| grpc | gRPC targets, including the Java PKCS#8 conversion |
| websocket | HTTP and WebSocket peers and gateways, including the combined HAProxy PEM and Jetty's test keystore |
| webtransport | WebTransport peers |
| masque-proxy | CONNECT-UDP peers |
| apache | Apache HTTP/2 fixture, also valid for localhost and IPv4 loopback |

For each new fixture, compare the public key emitted by `openssl pkey -pubout`
with `openssl x509 -pubkey -noout` on the adjacent certificate. Review the
issuer, subject, SANs, package consumers and any copies. Only then add its exact
path and file digest to the inventory. No directory is exempt. Jetty's keystore
password wraps only the public WebSocket test identity. The disposable DNS
fixtures generate their own management credentials at startup.
