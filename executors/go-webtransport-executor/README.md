# Go WebTransport executor

Native `webtransport-go` v0.11.1 client executor for
`webtransport.session-bidi-echo` and `webtransport.session-datagram-echo`. It
dials the worker endpoint while retaining the contract authority
`webtransport.plab.test`, proves HTTP/3 WebTransport session establishment,
then executes only the selected data path: either one deterministic 65,536-byte
bidirectional-stream echo or 32 deterministic 256-byte datagram echoes. It
verifies exact bytes and the selected payload hash and emits fail-closed,
scenario-specific normalized artifacts.

The result keeps `protocol` as `webtransport`. For extended CONNECT,
`requestProtocol` records `webtransport-h3`, the HTTP/3 `:protocol` value set by the
pinned dialer. Use the echo scenarios that require
`pseudo-protocol:webtransport-h3` in their validation checks.

The package tests compare the proof in each result and the validation check
with the request received by a loopback HTTP/3 server. The executor reports
the dialer's behavior without capturing headers at the target. Single-host
results are diagnostic only and provide no browser interoperability evidence.
