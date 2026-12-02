#!/bin/bash
# =============================================================
# generate-certs.sh - Local CA + TLS cert for the Traefik proxy
# =============================================================
# Membuat CA lokal (sekali) lalu leaf certificate untuk host
# *.localhost. Import ca.crt ke browser/OS agar tidak ada warning.
#
# Let's Encrypt tidak bisa dipakai untuk *.localhost (bukan domain
# publik); kalau nanti pakai domain asli, ganti cert ini dengan ACME.
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CERT_DIR="${SCRIPT_DIR}/traefik/certs"

if ! command -v openssl >/dev/null 2>&1; then
    echo "ERROR: openssl tidak ditemukan" >&2
    exit 1
fi

mkdir -p "$CERT_DIR"
cd "$CERT_DIR"

# SAN eksplisit per project: OpenSSL/curl menolak wildcard dua-label
# seperti "*.localhost", jadi setiap host didaftarkan sendiri.
CERT_CN="traefik.localhost"
SAN_LIST="DNS:localhost,DNS:traefik.localhost,IP:127.0.0.1,IP:::1"
if [[ -f "${SCRIPT_DIR}/projects.conf" ]]; then
    while IFS=: read -r name _rest; do
        [[ -z "$name" || "$name" =~ ^[[:space:]]*# ]] && continue
        name="$(echo "$name" | xargs)"
        [[ -z "$name" ]] && continue
        SAN_LIST+=",DNS:${name}.localhost"
    done < "${SCRIPT_DIR}/projects.conf"
fi

# CA lokal: hanya dibuat kalau belum ada, supaya trust store tetap valid.
if [[ ! -f ca.crt || ! -f ca.key ]]; then
    echo "Membuat CA lokal..."
    openssl req -x509 -newkey rsa:4096 -sha256 -days 3650 -nodes \
        -keyout ca.key -out ca.crt \
        -subj "/CN=FrankenPHP Local CA/O=FrankenPHP Local" \
        -addext "basicConstraints=critical,CA:TRUE" \
        -addext "keyUsage=critical,keyCertSign,cRLSign"
else
    echo "CA lokal sudah ada, dipakai ulang (ca.crt)."
fi

cat > san.cnf <<EOF
[req]
distinguished_name = dn
prompt = no

[dn]
CN = ${CERT_CN}

[ext]
basicConstraints = CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = ${SAN_LIST}
EOF

echo "Membuat leaf certificate *.localhost..."
openssl req -newkey rsa:2048 -nodes -keyout server.key -out server.csr -config san.cnf
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
    -out server.crt -days 397 -sha256 -extfile san.cnf -extensions ext

rm -f server.csr
chmod 600 ca.key server.key

echo ""
echo "Selesai. File di ${CERT_DIR}:"
echo "  ca.crt      -> import ke browser/OS sebagai trusted CA"
echo "  ca.key      -> JANGAN dibagikan"
echo "  server.crt  -> dipakai Traefik"
echo "  server.key  -> dipakai Traefik"
echo ""
echo "Setelah import ca.crt, restart browser lalu buka https://traefik.localhost/dashboard/"
