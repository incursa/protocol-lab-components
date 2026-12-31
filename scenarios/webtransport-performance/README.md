# WebTransport performance scenario pack

Authority-locked package copy of the public
`webtransport.session-bidi-echo` and `webtransport.session-datagram-echo`
contracts, their separate smoke load profiles, and their diagnostic suites.
[The authority lock](authority-lock.json) pins the public ProtocolLab commit
and the SHA-256 digest of each file.

Both scenarios require `webtransport-h3` in the extended CONNECT `:protocol`
field. The protocol family remains `webtransport`. Use an executor that
reports this distinction in the request proof and validation checks.
