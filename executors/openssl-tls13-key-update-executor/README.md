# OpenSSL TLS 1.3 KeyUpdate executor

This package supports exactly `tls.key-update.diagnostic` under `tls-diagnostic`.
It uses `SSL_key_update(SSL_KEY_UPDATE_NOT_REQUESTED)` and OpenSSL's message
callback to prove one genuine client-initiated KeyUpdate, target observation,
traffic-key generation transition, and exact deterministic post-update traffic.
It never enables key logging or publishes traffic-secret material.

Every other committed TLS identity returns explicit `unsupported`; unknown IDs
remain separate configuration errors.

For a supported run, pass the exact scenario, executor and implementation
archive versions in `PLAB_SCENARIO_PACKAGE_VERSION`,
`PLAB_EXECUTOR_PACKAGE_VERSION` and `PLAB_IMPLEMENTATION_PACKAGE_VERSION`.
Pair each with the lowercase SHA-256 of the same archive in the matching
`_PACKAGE_SHA256` variable. The executor records these pairs in
`runBinding.packageSnapshots`. Keep `PLAB_EXECUTOR_VERSION` and
`PLAB_LOAD_GENERATOR_VERSION` tied to the executable identities.

The source build fixes OpenSSL's build date and omits the Windows link
timestamp. Compare packages with the same target, linkage and toolchain.
