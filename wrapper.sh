#!/bin/bash
# Boot wrapper for postgres-pgrust. Runs as root under tini, then hands off to the
# upstream pgrust docker-entrypoint.sh, which handles initdb, POSTGRES_* env
# vars, /docker-entrypoint-initdb.d scripts and dropping to the postgres user.
set -euo pipefail

EXPECTED_VOLUME_MOUNT_PATH="/var/lib/postgresql/data"
SSL_DIR="${SSL_DIR:-$EXPECTED_VOLUME_MOUNT_PATH/certs}"
export SSL_DIR

log() { echo "postgres-pgrust: $*"; }
die() { echo "postgres-pgrust: $*" >&2; exit 1; }

# Only the server command gets the SSL treatment. Anything else (psql, bash,
# postgres --version) runs straight through the upstream entrypoint.
is_server_cmd=false
if [ "${1:-}" = "postgres" ] || [ "${1:0:1}" = "-" ]; then
  is_server_cmd=true
  for arg in "$@"; do
    case "$arg" in -'?'|--help|--describe-config|-V|--version) is_server_cmd=false ;; esac
  done
fi

if [ "$is_server_cmd" = true ]; then
  # --- Railway guard rails --------------------------------------------------
  # On Railway, the volume must be mounted where the data lives, otherwise the
  # database is written to the ephemeral container disk and lost on redeploy.
  if [ -n "${RAILWAY_ENVIRONMENT:-}" ] && [ "${RAILWAY_VOLUME_MOUNT_PATH:-}" != "$EXPECTED_VOLUME_MOUNT_PATH" ]; then
    die "Railway volume is mounted at '${RAILWAY_VOLUME_MOUNT_PATH:-<none>}', expected $EXPECTED_VOLUME_MOUNT_PATH. Update the volume mount path and redeploy."
  fi

  # Normalise trailing slashes, then make sure PGDATA lives on the volume.
  while [ "${PGDATA%/}" != "$PGDATA" ] && [ -n "${PGDATA%/}" ]; do PGDATA="${PGDATA%/}"; done
  export PGDATA
  case "$PGDATA" in
    "$EXPECTED_VOLUME_MOUNT_PATH"|"$EXPECTED_VOLUME_MOUNT_PATH"/*) ;;
    *) die "PGDATA ($PGDATA) must be inside $EXPECTED_VOLUME_MOUNT_PATH so it is stored on the volume." ;;
  esac
  if [ "$PGDATA" = "$EXPECTED_VOLUME_MOUNT_PATH" ]; then
    die "PGDATA must be a subdirectory of $EXPECTED_VOLUME_MOUNT_PATH (default: $EXPECTED_VOLUME_MOUNT_PATH/pgdata), because the certs/ folder shares the volume."
  fi

  # --- Volume lock ------------------------------------------------------------
  # A redeploy can briefly overlap the old and new containers on the same
  # volume. Hold an exclusive lock for the container's lifetime (fd 9 is
  # inherited by the server through every exec below) and wait for the old
  # container to let go before touching the data directory.
  LOCK_WAIT="${RUNTIME_LOCK_WAIT_SECONDS:-300}"
  case "$LOCK_WAIT" in ''|*[!0-9]*) LOCK_WAIT=300 ;; esac
  if command -v flock >/dev/null 2>&1 && { exec 9>>"$EXPECTED_VOLUME_MOUNT_PATH/.pgrust-runtime.lock"; } 2>/dev/null; then
    if ! flock -n -x 9; then
      log "another container still holds this volume; waiting up to ${LOCK_WAIT}s"
      flock -w "$LOCK_WAIT" -x 9 || die "volume was not released within ${LOCK_WAIT}s; refusing to start a second server on it"
    fi
  fi

  # --- Certificates -----------------------------------------------------------
  /usr/local/bin/init-ssl.sh

  # --- Server flags -----------------------------------------------------------
  # SSL settings go on the command line instead of into postgresql.conf, so
  # they apply to existing data directories too and are never duplicated.
  [ "${1:0:1}" = "-" ] && set -- postgres "$@"
  set -- "$@" \
    -c ssl=on \
    -c "ssl_cert_file=$SSL_DIR/server.crt" \
    -c "ssl_key_file=$SSL_DIR/server.key" \
    -c "ssl_ca_file=$SSL_DIR/root.crt"

  log "starting pgrust with SSL enabled (PGDATA=$PGDATA)"
fi

exec /usr/local/bin/docker-entrypoint.sh "$@"
