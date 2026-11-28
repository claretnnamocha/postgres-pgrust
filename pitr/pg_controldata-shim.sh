#!/bin/sh
# Minimal pg_controldata for pgrust images that do not ship the real tool
# (pgrust 0.4 dropped it). Installed only when no pg_controldata exists.
#
# The point-in-time recovery scripts read exactly one field from it,
# "Database system identifier", to name the cluster's folder in the bucket.
# That value is the first field of pg_control: a 64-bit little-endian integer
# at offset 0, the same in Postgres and pgrust (checked in test/pitr.sh
# against SELECT system_identifier FROM pg_control_system()).
data="${1:-${PGDATA:-}}"
[ "$data" = "-D" ] && data="${2:-}"
control="$data/global/pg_control"
if [ -z "$data" ] || [ ! -r "$control" ]; then
  echo "pg_controldata: could not open file \"$control\" for reading" >&2
  exit 1
fi
sysid=$(od -A n -t u8 -N 8 "$control" | tr -d ' ')
[ -n "$sysid" ] || { echo "pg_controldata: could not read \"$control\"" >&2; exit 1; }
echo "pg_control version number:            (not reported by this shim)"
echo "Database system identifier:           $sysid"
