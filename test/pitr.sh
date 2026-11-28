#!/usr/bin/env bash
# Point-in-time recovery test: the same env contract Railway's Postgres uses.
# usage: test/pitr.sh [image] [s3-image]
#   image     default postgres-pgrust:test
#   s3-image  default postgres-pgrust-s3:test (build it from test/s3/)
set -euo pipefail
IMAGE="${1:-postgres-pgrust:test}"
S3_IMAGE="${2:-postgres-pgrust-s3:test}"
NET="pitr-$$"; S3="s3-$$"; SRC="pitr-src-$$"; DST="pitr-dst-$$"; PLAIN="pitr-plain-$$"
PW=pitrtest
fails=0
pass() { echo "  PASS  $*"; }
fail() { echo "  FAIL  $*"; fails=$((fails + 1)); }
cleanup() {
  docker rm -f "$S3" "$SRC" "$DST" "$PLAIN" >/dev/null 2>&1 || true
  docker volume rm "$SRC" "$DST" "$PLAIN" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT

sql() { docker exec -e PGPASSWORD="$PW" "$1" psql -U postgres -h 127.0.0.1 -qAtX -c "$2"; }
wait_ready() {
  for _ in $(seq 1 90); do
    # TCP, not the socket: on first boot the entrypoint's temporary init
    # server answers on the socket only, then restarts.
    docker exec "$1" pg_isready -q -h 127.0.0.1 -U postgres 2>/dev/null && return 0
    sleep 2
  done
  docker logs "$1" 2>&1 | tail -40; return 1
}
wait_log() { # container pattern seconds
  for _ in $(seq 1 "$3"); do docker logs "$1" 2>&1 | grep -qE "$2" && return 0; sleep 1; done
  return 1
}

docker network create "$NET" >/dev/null
docker run -d --name "$S3" --network "$NET" --network-alias s3 "$S3_IMAGE" >/dev/null
for _ in $(seq 1 60); do
  docker exec "$S3" python3 -c "import ssl,urllib.request;urllib.request.urlopen('https://localhost:9000/',context=ssl._create_unverified_context())" >/dev/null 2>&1 && break
  sleep 1
done
docker exec "$S3" python3 -c "import ssl,urllib.request;urllib.request.urlopen(urllib.request.Request('https://localhost:9000/pitr',method='PUT'),context=ssl._create_unverified_context())"

# Test endpoint has a self-signed certificate; production buckets are verified.
COMMON=(-e "POSTGRES_PASSWORD=$PW" -e LOG_TO_STDOUT=true -e PGBACKREST_REPO1_STORAGE_VERIFY_TLS=n)
BUCKET=(BUCKET=pitr KEY=test SECRET=testsecret REGION=us-east-1 ENDPOINT=s3:9000)
archive_env=(); recover_env=()
for kv in "${BUCKET[@]}"; do archive_env+=(-e "WAL_ARCHIVE_$kv"); recover_env+=(-e "WAL_RECOVER_FROM_$kv"); done

echo "== without PITR variables nothing changes"
docker run -d --name "$PLAIN" -v "$PLAIN:/var/lib/postgresql/data" "${COMMON[@]}" "$IMAGE" >/dev/null
wait_ready "$PLAIN"
[ "$(sql "$PLAIN" 'show archive_mode')" = off ] && pass "archive_mode stays off" || fail "archive_mode changed without WAL_ARCHIVE_*"
docker exec "$PLAIN" test ! -e /etc/pgbackrest/pgbackrest.conf && pass "no pgBackRest config rendered" || fail "pgBackRest config rendered without WAL_ARCHIVE_*"

echo "== archiving and base backups (WAL_ARCHIVE_*)"
docker run -d --name "$SRC" --network "$NET" -v "$SRC:/var/lib/postgresql/data" "${COMMON[@]}" "${archive_env[@]}" "$IMAGE" >/dev/null
wait_ready "$SRC"
[ "$(sql "$SRC" 'show archive_mode')" = on ] && pass "archive_mode=on" || fail "archive_mode not on"
if wait_log "$SRC" "catalog verified" 240; then pass "first full backup taken and verified in S3"
else fail "no verified full backup"; docker logs "$SRC" 2>&1 | grep -iE "pgbackrest|error" | tail -20; fi
docker logs "$SRC" 2>&1 | grep -qE "checksum warning|invalid page checksum" \
  && fail "pgBackRest reported checksum problems (pgrust cache files not excluded?)" \
  || pass "no checksum warnings (pgrust cache files excluded)"
REPO=$(docker exec "$SRC" cat /var/lib/postgresql/data/pgdata/.pgbackrest_repo_path)
sysid=$(sql "$SRC" "select system_identifier from pg_control_system()")
[ "$REPO" = "/pgbackrest/cluster-$sysid" ] && pass "archive folder named after the cluster's system identifier" || fail "repo path $REPO does not match system identifier $sysid"

sql "$SRC" "create table t(id int primary key, note text); insert into t select g,'before' from generate_series(1,500) g; create extension vector; create table v(e vector(3)); insert into v values ('[1,2,3]')" >/dev/null
sql "$SRC" "select pg_switch_wal()" >/dev/null; sleep 3
TARGET=$(sql "$SRC" "select now()"); sleep 3
sql "$SRC" "insert into t select g,'after' from generate_series(501,800) g; delete from t where id <= 100" >/dev/null
sql "$SRC" "select pg_switch_wal()" >/dev/null
archived=f
for _ in $(seq 1 60); do
  archived=$(sql "$SRC" "select coalesce(last_archived_wal >= pg_walfile_name(pg_current_wal_lsn() - 1), false) from pg_stat_archiver")
  [ "$archived" = t ] && break; sleep 2
done
[ "$archived" = t ] && pass "WAL past the target archived" || fail "WAL not archived"
[ "$(sql "$SRC" "select failed_count from pg_stat_archiver")" = 0 ] && pass "no failed archive pushes" || fail "archive pushes failed"

echo "== point-in-time restore (WAL_RECOVER_FROM_* + POSTGRES_RECOVERY_TARGET_TIME)"
docker run -d --name "$DST" --network "$NET" -v "$DST:/var/lib/postgresql/data" "${COMMON[@]}" "${recover_env[@]}" \
  -e "WAL_RECOVER_FROM_PATH=$REPO" -e "POSTGRES_RECOVERY_TARGET_TIME=$TARGET" "$IMAGE" >/dev/null
wait_ready "$DST"
for _ in $(seq 1 60); do [ "$(sql "$DST" 'select pg_is_in_recovery()' 2>/dev/null)" = f ] && break; sleep 2; done
got=$(sql "$DST" "select count(*)||'/'||min(id)||'/'||max(id)||'/'||string_agg(distinct note,',') from t")
[ "$got" = "500/1/500/before" ] && pass "restored to the target exactly (500 rows, none from after)" || fail "restore mismatch: $got"
[ "$(sql "$DST" 'select e from v')" = "[1,2,3]" ] && pass "extension data (vector) restored" || fail "vector data missing"
[ "$(sql "$DST" 'select pg_is_in_recovery()')" = f ] && pass "restored database promoted" || fail "still in recovery"
sql "$DST" "insert into t values (9999,'new')" >/dev/null && pass "restored database accepts writes" || fail "restored database read-only"
docker restart "$DST" >/dev/null; wait_ready "$DST"
[ "$(sql "$DST" 'select count(*) from t')" = 501 ] && pass "restored database survives a restart" || fail "restart after restore lost data"
[ "$(docker exec -e PGPASSWORD="$PW" "$DST" psql "host=127.0.0.1 user=postgres sslmode=require" -qAtX -c 'select ssl from pg_stat_ssl where pid = pg_backend_pid()')" = t ] \
  && pass "restored database serves TLS" || fail "no TLS after restore"
[ "$(sql "$SRC" 'select count(*) from t')" = 700 ] && pass "source untouched" || fail "source changed"

if [ "$fails" -gt 0 ]; then echo "$fails PITR test(s) failed"; exit 1; fi
echo "All PITR tests passed."
