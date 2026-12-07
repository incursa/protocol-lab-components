# Third-party notices

This package links OpenSSL. Windows packages include OpenSSL `3.3.0` runtime
libraries from Strawberry Perl; Linux packages statically link hash-verified
OpenSSL `3.3.0` source compiled in the pinned Alpine build image. OpenSSL is
configured without the optional secure-memory heap, which this KeyUpdate
harness does not use, or the optional Linux AF_ALG engine. OpenSSL is licensed
under Apache-2.0. The package builder
includes the Apache License 2.0 text under `third-party-licenses/openssl/`.

- Project: OpenSSL
- Source: https://github.com/openssl/openssl
- License: Apache-2.0
