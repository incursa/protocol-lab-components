#!/usr/bin/env bash
set -euo pipefail

export H2O_ROOT=/usr/local
name="${PLAB_SERVER_NAME:-peer.plab.test}"
[[ "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] || exit 64
sed -i "s/peer[.]plab[.]test/$name/g" /etc/h2o/h2o.conf

if [[ ! -s /etc/h2o/certs/localhost.crt || ! -s /etc/h2o/certs/localhost.key ]]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 7 \
    -subj /CN=localhost \
    -addext "subjectAltName=DNS:localhost,DNS:host.docker.internal,DNS:$name" \
    -keyout /etc/h2o/certs/localhost.key \
    -out /etc/h2o/certs/localhost.crt \
    >/dev/null 2>&1
fi

exec "$@"
