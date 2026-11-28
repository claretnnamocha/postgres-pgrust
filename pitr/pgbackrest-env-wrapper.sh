#!/bin/sh
# Installed as /usr/local/bin/pgbackrest, ahead of /usr/bin/pgbackrest on PATH.
#
# Lines 1 and 2 match Railway's postgres-ssl pgbackrest-env-wrapper.sh (MIT):
# wrapper.sh renders these template settings into command-specific config,
# and passing them to pgBackRest produces unknown-option warnings on stdout,
# corrupting info --output=json even when the command succeeds.
unset PGBACKREST_BACKUP_PROCESS_MAX
unset PGBACKREST_ARCHIVE_PUSH_PROCESS_MAX
unset PGBACKREST_ARCHIVE_GET_PROCESS_MAX
unset PGBACKREST_RESTORE_PROCESS_MAX

# pgrust addition. pgrust keeps its relation cache in pg_internal.init.pgrust
# (one per database, plus global/). Postgres's own pg_internal.init is
# skipped by pgBackRest automatically, but this name is not, and its size is
# not a multiple of the page size, so pgBackRest records it as a checksum
# failure and later REFUSES TO RESTORE that backup. The file is a cache that
# pgrust rebuilds on startup, so leave it out of every backup.
for arg in "$@"; do
  if [ "$arg" = backup ]; then
    data="${PGBACKREST_PG1_PATH:-${PGDATA:-/var/lib/postgresql/data/pgdata}}"
    if [ -d "$data" ]; then
      # Excludes are paths relative to the data directory. Names never contain
      # whitespace (global/ or base/<oid>/), so word splitting is safe.
      excludes=$(cd "$data" && find . -name 'pg_internal.init.pgrust' -type f 2>/dev/null | sed 's#^\./#--exclude=#')
      # shellcheck disable=SC2086
      exec /usr/bin/pgbackrest $excludes "$@"
    fi
    break
  fi
done

# Keep native options, argument boundaries, exit status, and signal delivery.
exec /usr/bin/pgbackrest "$@"
