#!/bin/sh
# Generate the self-signed certificate Traefik serves for the shared host.
#
#   ./docker/tls/generate.sh 203.0.113.10
#
# The SAN always includes localhost and 127.0.0.1, plus the supplied host as a
# DNS name or IP address. Run this before starting docker-compose.infra.yml.
# Set FORCE=true to replace an existing certificate.
set -eu

HOST="${1:-${PUBLIC_HOST:-localhost}}"
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CRT="$DIR/fullchain.pem"
KEY="$DIR/privkey.pem"

if [ -s "$CRT" ] && [ -s "$KEY" ] && [ "${FORCE:-false}" != "true" ]; then
    echo "Certificate already exists in $DIR (FORCE=true to regenerate)."
    exit 0
fi

SAN="DNS:localhost,IP:127.0.0.1"
case "$HOST" in
    localhost|127.0.0.1) ;;
    *[!0-9.]*) SAN="$SAN,DNS:$HOST" ;;
    *) SAN="$SAN,IP:$HOST" ;;
esac

umask 077
openssl req -x509 -nodes -newkey rsa:2048 -days 825 \
    -keyout "$KEY" \
    -out "$CRT" \
    -subj "/CN=$HOST" \
    -addext "subjectAltName=$SAN" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
    -addext "extendedKeyUsage=serverAuth"
chmod 600 "$KEY"
chmod 644 "$CRT"

echo "Wrote $CRT"
echo "Wrote $KEY"
