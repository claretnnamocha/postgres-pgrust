#!/bin/bash
# Apply the server defaults Railway's own Postgres image ships with, so the
# dashboard behaves the same on pgrust.
#
#   * shared_preload_libraries includes pg_stat_statements: the Stats tab's
#     "Query Statistics" panel reads that view, and the extension only works
#     when the library is preloaded.
#
# Runs in two places:
#   * /docker-entrypoint-initdb.d on first boot (as postgres), so a new
#     database has it from the start;
#   * wrapper.sh on every later boot (as root), so older volumes get it too.
#
# Never fights the user: if postgresql.auto.conf assigns the setting (ALTER
# SYSTEM), that choice wins and nothing is changed.
set -euo pipefail

PGDATA_DIR="${1:-${PGDATA:?PGDATA is not set}}"
CONF="$PGDATA_DIR/postgresql.conf"
AUTO_CONF="$PGDATA_DIR/postgresql.auto.conf"
PRELOAD="pg_stat_statements"

log() { echo "pg-defaults: $*"; }

[ -f "$CONF" ] || { log "no $CONF yet; skipping"; exit 0; }

# Value of the last uncommented assignment of a setting in a file, quotes and
# whitespace stripped ("" when unset).
last_value() {
  grep -E "^[[:space:]]*$1[[:space:]]*=" "$2" 2>/dev/null | tail -1 \
    | sed -E "s/^[^=]*=[[:space:]]*//; s/[[:space:]]*(#.*)?$//; s/^'//; s/'$//; s/[[:space:]]//g" || true
}

if grep -qE '^[[:space:]]*shared_preload_libraries[[:space:]]*=' "$AUTO_CONF" 2>/dev/null; then
  current="$(last_value shared_preload_libraries "$AUTO_CONF")"
  case ",$current," in
    *",$PRELOAD,"*) ;;
    *) log "shared_preload_libraries was set with ALTER SYSTEM ('$current'); leaving it alone. The Stats tab's Query Statistics needs $PRELOAD in that list." ;;
  esac
  exit 0
fi

current="$(last_value shared_preload_libraries "$CONF")"
case ",$current," in
  *",$PRELOAD,"*) exit 0 ;;
esac

new="${current:+$current,}$PRELOAD"
printf "\n# Added by postgres-pgrust (matches Railway's Postgres image)\nshared_preload_libraries = '%s'\n" "$new" >> "$CONF"
sync "$CONF" 2>/dev/null || true
log "shared_preload_libraries = '$new'"
