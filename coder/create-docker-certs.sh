#!/bin/bash
# Create the mTLS certificates for the docker daemon in pve01-workspaces.
# Usage: ./create-docker-certs.sh <ip of pve01-workspaces> <output directory>
set -euo pipefail
umask 077

IP="${1:?ip missing}"
OUT="${2:?output directory missing}"
DAYS=3650

mkdir -p "$OUT/server" "$OUT/client"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT # The CA key is not kept: to renew, run this again and replace all files

openssl req -x509 -newkey rsa:4096 -nodes -sha256 -days "$DAYS" -subj "/CN=coder docker CA" \
  -keyout "$TMP/ca-key.pem" -out "$TMP/ca.pem" 2>/dev/null

issue() { # directory, common name, extensions
  openssl req -newkey rsa:4096 -nodes -subj "/CN=$2" -keyout "$OUT/$1/key.pem" -out "$TMP/$1.csr" 2>/dev/null
  openssl x509 -req -sha256 -days "$DAYS" -in "$TMP/$1.csr" -CA "$TMP/ca.pem" -CAkey "$TMP/ca-key.pem" \
    -CAcreateserial -extfile <(printf '%b' "$3") -out "$OUT/$1/cert.pem" 2>/dev/null
  cp "$TMP/ca.pem" "$OUT/$1/ca.pem"
}
issue server pve01-workspaces "subjectAltName=IP:$IP\nextendedKeyUsage=serverAuth"
issue client coder "extendedKeyUsage=clientAuth"

echo "Created $OUT/server (for pve01-workspaces) and $OUT/client (for Coder)"
