# Kestrel HTTP/3 Implementation

`kestrel-http3` is a lane-scoped Protocol Lab implementation package for HTTP/3 over Kestrel. It is intentionally separate from `kestrel-http1` and `kestrel-http2` so inventory can select exactly the protocol lane under test.

The package manifest identifies the package version. The build attestation records the checkout revision separately from the self-contained executable.

## Supported

- Protocol family: `h3`
- Protocol version: `http/3`
- Test cases: `http3.core.status`, `http3.payload.bytes.1kb`, `http3.payload.bytes.64kb`, `http3.payload.bytes.1mb`, `http3.headers.response-headers-50x32`, `http3.protocol.qpack-repeated-headers`
- Scenarios: `http3.core.status`, `http3.payload.bytes.1kb`, `http3.payload.bytes.64kb`, `http3.payload.bytes.1mb`, `http3.headers.response-headers-50x32`, `http3.protocol.qpack-repeated-headers`

## Known Unsupported

- HTTP/1
- HTTP/2 and h2c
- raw QUIC
- WebSocket
- server-sent events

## Local Smoke

The target creates a short-lived, loopback-only self-signed certificate for
each process. The admitted package contains a self-contained Linux x64 target;
for source smoke, run:

```powershell
dotnet run --project ./implementations/kestrel-http3/src/KestrelHttp3.csproj --no-launch-profile
```

Then use an HTTP/3-capable client against:

```text
https://127.0.0.1:8443/health
```

## Build Package

```powershell
pwsh ./scripts/package/Build-KestrelHttp3Package.ps1
```
