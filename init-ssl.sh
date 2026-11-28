#!/bin/bash
# Generate (or renew) a self-signed root CA and a server certificate for pgrust.
#
# Runs as root from wrapper.sh on EVERY boot, before the server starts. It is
# idempotent: a complete, valid set of certificates is kept untouched, so
# clients that pinned root.crt keep working across restarts and redeploys.
# Certificates are regenerated only when they are missing, incomplete, expire
# within 30 days, or lack the x509v3 subjectAltName that verify-full needs.
set -euo pipefail

SSL_DIR="${SSL_DIR:-/var/lib/postgresql/data/certs}"
SSL_ROOT_KEY="$SSL_DIR/root.key"
SSL_ROOT_CRT="$SSL_DIR/root.crt"
SSL_SERVER_KEY="$SSL_DIR/server.key"
SSL_SERVER_CSR="$SSL_DIR/server.csr"
SSL_SERVER_CRT="$SSL_DIR/server.crt"
SSL_V3_EXT="$SSL_DIR/v3.ext"
RENEW_WINDOW_SECONDS=2592000 # 30 days

certs_are_valid() {
  [ -s "$SSL_ROOT_CRT" ] && [ -s "$SSL_SERVER_CRT" ] && [ -s "$SSL_SERVER_KEY" ] \
    && openssl x509 -checkend "$RENEW_WINDOW_SECONDS" -noout -in "$SSL_SERVER_CRT" >/dev/null 2>&1 \
    && openssl x509 -noout -text -in "$SSL_SERVER_CRT" 2>/dev/null | grep -q "DNS:localhost"
}

# A bad SSL_CERT_DAYS must never stop the database from booting: warn and fall
# back to the default instead.
SSL_CERT_DAYS_VALUE="${SSL_CERT_DAYS:-820}"
case "$SSL_CERT_DAYS_VALUE" in
  ''|0|*[!0-9]*)
    echo "init-ssl: SSL_CERT_DAYS='${SSL_CERT_DAYS:-}' is not a positive integer; using 820" >&2
    SSL_CERT_DAYS_VALUE=820
    ;;
esac

mkdir -p "$SSL_DIR"

if certs_are_valid; then
  echo "init-ssl: valid certificates found in $SSL_DIR; keeping them"
else
  echo "init-ssl: generating self-signed certificates in $SSL_DIR (valid for ${SSL_CERT_DAYS_VALUE} days)"

  # Root CA: reuse it if it is still good, so clients that pinned root.crt
  # (sslmode=verify-ca / verify-full) survive a server certificate renewal.
  if [ -s "$SSL_ROOT_CRT" ] && [ -s "$SSL_ROOT_KEY" ] \
    && openssl x509 -checkend "$RENEW_WINDOW_SECONDS" -noout -in "$SSL_ROOT_CRT" >/dev/null 2>&1 \
    && [ "$(openssl x509 -noout -pubkey -in "$SSL_ROOT_CRT" 2>/dev/null)" = "$(openssl pkey -pubout -in "$SSL_ROOT_KEY" 2>/dev/null)" ]; then
    echo "init-ssl: reusing existing root CA; re-signing the server certificate only"
  else
    openssl req -new -x509 -days "$((SSL_CERT_DAYS_VALUE * 2))" -nodes -text \
      -out "$SSL_ROOT_CRT" -keyout "$SSL_ROOT_KEY" -subj "/CN=pgrust-root-ca" 2>/dev/null
  fi

  # Server key + CSR
  openssl req -new -nodes -text \
    -out "$SSL_SERVER_CSR" -keyout "$SSL_SERVER_KEY" -subj "/CN=localhost" 2>/dev/null

  # SANs: localhost always; plus the Railway private and public domains when
  # present, plus anything extra in SSL_EXTRA_SANS (comma separated, e.g.
  # "DNS:db.example.com,IP:10.0.0.5").
  SSL_SAN="DNS:localhost,IP:127.0.0.1"
  [ -n "${RAILWAY_PRIVATE_DOMAIN:-}" ] && SSL_SAN="${SSL_SAN},DNS:${RAILWAY_PRIVATE_DOMAIN}"
  [ -n "${RAILWAY_TCP_PROXY_DOMAIN:-}" ] && SSL_SAN="${SSL_SAN},DNS:${RAILWAY_TCP_PROXY_DOMAIN}"
  [ -n "${SSL_EXTRA_SANS:-}" ] && SSL_SAN="${SSL_SAN},${SSL_EXTRA_SANS}"

  cat >| "$SSL_V3_EXT" <<EOF
[v3_req]
authorityKeyIdentifier = keyid, issuer
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = ${SSL_SAN}
EOF

  rm -f "$SSL_DIR/root.srl"
  openssl x509 -req -in "$SSL_SERVER_CSR" -extfile "$SSL_V3_EXT" -extensions v3_req -text \
    -days "$SSL_CERT_DAYS_VALUE" -CA "$SSL_ROOT_CRT" -CAkey "$SSL_ROOT_KEY" -CAcreateserial \
    -out "$SSL_SERVER_CRT" 2>/dev/null

  rm -f "$SSL_SERVER_CSR"
  echo "init-ssl: server certificate SANs: ${SSL_SAN}"
fi

# Postgres refuses to start if the key is readable by anyone but its owner.
chown -R postgres:postgres "$SSL_DIR"
chmod 700 "$SSL_DIR"
chmod 600 "$SSL_ROOT_KEY" "$SSL_SERVER_KEY"
chmod 644 "$SSL_ROOT_CRT" "$SSL_SERVER_CRT"

# Make sure a snapshot taken right after boot captures complete files.
sync "$SSL_DIR"/* "$SSL_DIR" 2>/dev/null || sync
