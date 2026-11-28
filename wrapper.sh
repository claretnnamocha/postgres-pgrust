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

  # --- Server defaults on existing volumes ----------------------------------
  # New databases get these from /docker-entrypoint-initdb.d; volumes created
  # before a default was introduced get it here.
  if [ -s "$PGDATA/PG_VERSION" ]; then
    /usr/local/bin/pg-defaults.sh "$PGDATA"
  fi

  # --- Point-in-time recovery ------------------------------------------------
  # Same env contract and code as Railway's own Postgres image (see pitr.sh).
  # With no WAL_ARCHIVE_* / WAL_RECOVER_FROM_* variables every step below is a
  # no-op. On an empty volume with WAL_RECOVER_FROM_* + a target time, this is
  # where the database is restored from the bucket, before initdb would run.
  POSTGRES_CONF_FILE="$PGDATA/postgresql.conf"
  UPGRADE_MARKER_FILE="$EXPECTED_VOLUME_MOUNT_PATH/.railway-major-upgrade.json"
  pitr_active=false
  if [ -n "${WAL_ARCHIVE_BUCKET:-}${WAL_RECOVER_FROM_BUCKET:-}" ]; then pitr_active=true; fi
  # The copied code is written for plain `set -e`.
  set +u +o pipefail
  # shellcheck source=pitr/pitr.sh
  . /usr/local/bin/pitr.sh
  compute_volume_thresholds
  if [ -z "${WAL_DROP_THRESHOLD_MB:-}" ]; then
    export WAL_DROP_THRESHOLD_MB="$COMPUTED_WAL_DROP_MB"
  fi
  render_pgbackrest_conf
  restore_from_pgbackrest_if_empty_volume
  clear_pgbackrest_state_if_disabled
  apply_pgbackrest_archive_conf
  configure_pgbackrest_recovery
  if [ "$pitr_active" = true ]; then
    # Keep pgBackRest's libpq calls on the local socket (an app-style
    # PGHOST=<private domain> would make it try to reach itself over the
    # network). Same as Railway's image.
    unset PGHOST PGHOSTADDR PGPORT
    if [ -n "${WAL_ARCHIVE_BUCKET:-}" ] && [ -f "$PGDATA/global/pg_control" ] && [ ! -f "$PGBACKREST_REPO_PATH_MARKER" ]; then
      log "pgbackrest: pre-fork repo-path marker = $(derive_pgbackrest_repo_path)"
    fi
    reanchor_pgbackrest_repo_path_if_reidentified || true
  fi
  set -u -o pipefail

  # --- Server flags -----------------------------------------------------------
  # SSL settings go on the command line instead of into postgresql.conf, so
  # they apply to existing data directories too and are never duplicated.
  [ "${1:0:1}" = "-" ] && set -- postgres "$@"
  set -- "$@" \
    -c ssl=on \
    -c "ssl_cert_file=$SSL_DIR/server.crt" \
    -c "ssl_key_file=$SSL_DIR/server.key" \
    -c "ssl_ca_file=$SSL_DIR/root.crt"

  # --- Connections -----------------------------------------------------------
  # Railway's Postgres image runs with max_connections = 500 (room for
  # PgBouncer). pgrust runs every session as a thread in ONE process, so the
  # whole server shares one open-file limit and needs about 68 descriptors per
  # session (plus ~50 background sessions). Raise the soft limit as far as the
  # container allows, then ask for 500 or as many as actually fit.
  #
  # Passed on the command line, recomputed every boot, so it follows the
  # platform's limit. Precedence, highest first:
  #   1. a -c max_connections=N flag in the start command
  #   2. PG_MAX_CONNECTIONS (also the escape hatch: it overrides a stored
  #      ALTER SYSTEM value that is too high for the server to start)
  #   3. ALTER SYSTEM SET max_connections (postgresql.auto.conf)
  #   4. default: 500, capped to what the open-file limit fits
  ulimit -n "$(ulimit -Hn)" 2>/dev/null || true
  nofile="$(ulimit -n)"
  if [ "$nofile" = unlimited ]; then fits=100000; else fits=$(( nofile / 70 - 50 )); fi
  user_set_max=false
  case " $* " in *"max_connections="*) user_set_max=true ;; esac
  if [ "$user_set_max" = false ] && [ -z "${PG_MAX_CONNECTIONS:-}" ]; then
    stored="$(grep -E '^[[:space:]]*max_connections[[:space:]]*=' "$PGDATA/postgresql.auto.conf" 2>/dev/null | tail -1 | grep -oE '[0-9]+' | head -1 || true)"
    if [ -n "$stored" ]; then
      user_set_max=true
      if [ "$stored" -gt "$fits" ]; then
        log "WARNING: max_connections=$stored (ALTER SYSTEM) needs more open files than the limit of $nofile allows (about $fits fit). pgrust will refuse to start; set PG_MAX_CONNECTIONS=$fits to override it." >&2
      fi
    fi
  fi
  if [ "$user_set_max" = false ]; then
    wanted="${PG_MAX_CONNECTIONS:-500}"
    case "$wanted" in ''|0|*[!0-9]*) log "PG_MAX_CONNECTIONS='$wanted' is not a positive integer; using 500" >&2; wanted=500 ;; esac
    if [ -n "${PG_MAX_CONNECTIONS:-}" ] && [ "$wanted" -gt "$fits" ]; then
      log "WARNING: PG_MAX_CONNECTIONS=$wanted needs more open files than the limit of $nofile allows (about $fits fit); capping to $fits" >&2
    fi
    if [ "$fits" -ge "$wanted" ]; then
      max_conn="$wanted"
    elif [ "$fits" -ge 20 ]; then
      max_conn="$fits"
      log "open-file limit is $nofile, which fits $fits connections; using max_connections=$fits instead of $wanted"
    else
      max_conn=""
      log "open-file limit is only $nofile; leaving max_connections at pgrust's default" >&2
    fi
    [ -n "$max_conn" ] && set -- "$@" -c "max_connections=$max_conn"
  fi

  log "starting pgrust with SSL enabled (PGDATA=$PGDATA, open-file limit ${nofile}, max_connections ${max_conn:-user-set})"

  if [ "$pitr_active" = true ]; then
    set +u +o pipefail
    # Background helpers: stanza bootstrap and the backup watcher (first base
    # backup once archiving is healthy, then weekly full + daily diff).
    bootstrap_pgbackrest_stanza
    fork_pgbackrest_backup_watcher
    # Replaying WAL toward a PITR target: tighter restartpoints so pg_wal is
    # reclaimed during a long replay (Railway's image does the same).
    if [ -f "$PGDATA/recovery.signal" ] && [ -n "${WAL_RECOVER_FROM_BUCKET:-}" ]; then
      log "pgbackrest: checkpoint_timeout=${PITR_RECOVERY_CHECKPOINT_TIMEOUT} max_wal_size=${PITR_RECOVERY_MAX_WAL_SIZE} for this replay boot"
      set -- "$@" -c "checkpoint_timeout=${PITR_RECOVERY_CHECKPOINT_TIMEOUT}" -c "max_wal_size=${PITR_RECOVERY_MAX_WAL_SIZE}"
    fi
    set -u -o pipefail
  fi

  # --- Logs --------------------------------------------------------------------
  # Postgres writes every log level to stderr, and platforms such as Railway
  # read the stream as the severity, so routine lines (checkpoints, startup)
  # show up as errors. LOG_TO_STDOUT=true sends the server log to stdout
  # instead, matching Railway's own Postgres image. Unset keeps stderr.
  case "${LOG_TO_STDOUT:-}" in
    true|1)
      log "LOG_TO_STDOUT=${LOG_TO_STDOUT}: sending the server log to stdout"
      exec 2>&1
      ;;
  esac

  if [ "$pitr_active" = true ]; then
    # The helpers above are this shell's children, so the server cannot be
    # exec'd in our place: postgres would inherit them and PANIC on their
    # SIGCHLD. Run it in the foreground instead. tini -g still delivers the
    # stop signal to this process group (the helpers run under setsid or
    # ignore it), and a clean exit nobody asked for exits nonzero so the
    # restart policy brings the database back. Same shape as Railway's image.
    STOP_REQUESTED=0
    trap 'STOP_REQUESTED=1' TERM INT
    ENTRYPOINT_EXIT=0
    /usr/local/bin/docker-entrypoint.sh "$@" || ENTRYPOINT_EXIT=$?
    [ "$ENTRYPOINT_EXIT" -ne 0 ] && exit "$ENTRYPOINT_EXIT"
    [ "$STOP_REQUESTED" = 1 ] && exit 0
    log "postgres exited cleanly but no stop was requested; exiting nonzero so the restart policy can recover the database"
    exit 1
  fi
fi

exec /usr/local/bin/docker-entrypoint.sh "$@"
