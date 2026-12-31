# XQUIC HTTP/3 peer

`xquic-http3` packages the digest-pinned upstream XQUIC interop image as a
server-only target for `http3.external.peer-characterization`. It is paired
with the separately packaged `xquic-http3-client` executor.

The launch command stages a 17-byte index file and runs `demo_server -D /tmp/www`.
Both `GET /` and `GET /index.html` return HTTP/3 status 200 with the same
body, matching content length and response FIN. Other paths use normal file
serving. The package supplies no canonical byte fixtures or benchmark results.

Rebuild the wrapper image before running the peer. Its GCC stage compiles
`docker/root-index.c` and copies only the shared library into the pinned
XQUIC image. The launch command sets `LD_PRELOAD` for the server alone.
The upstream sample opens `/tmp/www/` as a directory for `GET /` and can
report a negative length. The library redirects only that exact binary
read to `/tmp/www/index.html`. It relies on the Linux x64 image's glibc
and the sample's use of `fopen`.

This is not a raw QUIC package. The exact decision is retained in
`docs/raw-quic-interop-image-feasibility-2026-07-16.md`.

```powershell
pwsh ./scripts/package/Build-XquicHttp3Package.ps1
pwsh ./implementations/xquic-http3/run.ps1 -PlanOnly
```
