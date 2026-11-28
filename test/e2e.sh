#!/bin/bash
# End-to-end test for the postgres-pgrust image.
# usage: test/e2e.sh [image]   (default: postgres-pgrust:test)
set -euo pipefail

IMAGE="${1:-postgres-pgrust:test}"
ID="postgres-pgrust-e2e-$$"
NET="$ID-net"
VOL="$ID-vol"
ALIAS="db.railway.internal"
PASS="e2e-$(date +%s)"

cleanup() {
  docker rm -f "$ID" >/dev/null 2>&1 || true
  docker volume rm "$VOL" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  rm -f "/tmp/$ID-root.crt"
}
trap cleanup EXIT

pass() { echo "  PASS  $*"; }
fail() { echo "  FAIL  $*" >&2; docker logs "$ID" 2>&1 | tail -40 >&2 || true; exit 1; }

start() {
  docker run -d --name "$ID" --network "$NET" --network-alias "$ALIAS" \
    -e POSTGRES_PASSWORD="$PASS" -e POSTGRES_DB=appdb \
    -e RAILWAY_ENVIRONMENT=test -e RAILWAY_VOLUME_MOUNT_PATH=/var/lib/postgresql/data \
    -e RAILWAY_PRIVATE_DOMAIN="$ALIAS" -e RAILWAY_DEPLOYMENT_DRAINING_SECONDS=60 -e SSL_CERT_DAYS=820 \
    -e POSTGRES_USER=postgres -e PGDATA=/var/lib/postgresql/data/pgdata \
    -e PGHOST="$ALIAS" -e PGPORT=5432 -e PGUSER=postgres -e PGPASSWORD="$PASS" -e PGDATABASE=appdb \
    -e DATABASE_URL="postgresql://postgres:$PASS@$ALIAS:5432/appdb" "$@" \
    -v "$VOL:/var/lib/postgresql/data" "$IMAGE" >/dev/null
  for _ in $(seq 1 90); do
    [ "$(docker inspect -f '{{.State.Health.Status}}' "$ID" 2>/dev/null)" = healthy ] && return 0
    [ "$(docker inspect -f '{{.State.Running}}' "$ID")" = true ] || fail "container exited during startup"
    sleep 1
  done
  fail "container did not become healthy"
}

# Run psql from a separate client container, over the network, like a real app.
client() {
  local pw="$1" conninfo="$2" sql="$3"
  docker run --rm --network "$NET" -v "/tmp/$ID-root.crt:/root.crt:ro" -e PGPASSWORD="$pw" \
    --entrypoint psql "$IMAGE" "$conninfo" -tAc "$sql"
}

docker network create "$NET" >/dev/null
docker volume create "$VOL" >/dev/null

echo "== first boot"
start
docker cp "$ID:/var/lib/postgresql/data/certs/root.crt" "/tmp/$ID-root.crt"
pass "server initialised and healthy"

[ "$(client "$PASS" "host=$ALIAS dbname=appdb user=postgres sslmode=require" \
  'select ssl from pg_stat_ssl where pid = pg_backend_pid()')" = t ] && pass "sslmode=require uses TLS" || fail "sslmode=require"

client "$PASS" "host=$ALIAS dbname=appdb user=postgres sslmode=verify-full sslrootcert=/root.crt" 'select 1' >/dev/null \
  && pass "sslmode=verify-full against RAILWAY_PRIVATE_DOMAIN" || fail "verify-full"

if client wrong "host=$ALIAS user=postgres sslmode=require" 'select 1' >/dev/null 2>&1; then
  fail "wrong password was accepted"
else
  pass "wrong password rejected"
fi

client "$PASS" "host=$ALIAS dbname=appdb user=postgres sslmode=require" \
  'create table e2e(v int); insert into e2e values (42)' >/dev/null

echo "== Railway dashboard operations"
URL="host=$ALIAS dbname=appdb user=postgres sslmode=require"
[ "$(client "$PASS" "$URL" "select count(*) from information_schema.tables where table_schema='public' and table_name='e2e'")" = 1 ] \
  && pass "Data tab: table listing" || fail "table listing"
client "$PASS" "$URL" "select count(*) from information_schema.columns where table_name='e2e'; select pg_size_pretty(pg_database_size(current_database()))" >/dev/null \
  && pass "Stats: columns and database size" || fail "stats queries"
[ "$(client "$PASS" "$URL" "show shared_preload_libraries")" = pg_stat_statements ] \
  && pass "Railway defaults: pg_stat_statements preloaded" || fail "pg_stat_statements not preloaded"
client "$PASS" "$URL" "create extension if not exists pg_stat_statements; select count(*) from pg_stat_statements" >/dev/null \
  && pass "Stats: Query Statistics (pg_stat_statements) works" || fail "pg_stat_statements unusable"
MAXC="$(client "$PASS" "$URL" "show max_connections")"
NOFILE="$(docker exec "$ID" bash -c 'ulimit -Hn')"
if [ "$NOFILE" = unlimited ]; then WANT=500; else WANT=$(( NOFILE / 70 - 50 )); [ "$WANT" -gt 500 ] && WANT=500; fi
[ "$MAXC" = "$WANT" ] && pass "Railway defaults: max_connections=$MAXC (open-file limit $NOFILE)" || fail "max_connections=$MAXC, expected $WANT"
client "$PASS" "$URL" "create extension if not exists vector; create extension if not exists pg_trgm" >/dev/null \
  && pass "Extensions: vector and pg_trgm install" || fail "extensions"
NEWPASS="rotated-$(date +%s)"
client "$PASS" "$URL" "alter user postgres with password '$NEWPASS'" >/dev/null
if client "$PASS" "$URL" 'select 1' >/dev/null 2>&1; then fail "old password still works after regenerate"; fi
client "$NEWPASS" "$URL" 'select 1' >/dev/null && pass "Config: regenerate password (old rejected, new accepted)" || fail "new password rejected"
PASS="$NEWPASS"

echo "== restart keeps data and certificates"
FP1=$(docker exec "$ID" openssl x509 -noout -fingerprint -in /var/lib/postgresql/data/certs/server.crt)
docker restart "$ID" >/dev/null
for _ in $(seq 1 60); do docker exec "$ID" pg_isready -h /var/run/postgresql -q && break; sleep 1; done
[ "$(client "$PASS" "host=$ALIAS dbname=appdb user=postgres sslmode=require" 'select v from e2e')" = 42 ] \
  && pass "data persisted" || fail "data lost after restart"
FP2=$(docker exec "$ID" openssl x509 -noout -fingerprint -in /var/lib/postgresql/data/certs/server.crt)
[ "$FP1" = "$FP2" ] && pass "certificates kept" || fail "certificates rotated on a plain restart"
LOGS=$(docker logs "$ID" 2>&1)
if grep -qiE 'crash recovery|not properly shut down' <<<"$LOGS"; then fail "unclean shutdown on restart"; else pass "clean shutdown"; fi

echo "== renewal keeps the root CA"
docker rm -f "$ID" >/dev/null
docker run --rm -v "$VOL:/var/lib/postgresql/data" --entrypoint bash "$IMAGE" -c \
  'cd /var/lib/postgresql/data/certs && openssl x509 -req -in <(openssl req -new -key server.key -subj /CN=localhost) \
   -CA root.crt -CAkey root.key -days 5 -out server.crt 2>/dev/null && chown postgres:postgres server.crt'
start
LOGS=$(docker logs "$ID" 2>&1)
grep -q 're-signing the server certificate only' <<<"$LOGS" && pass "expiring server cert renewed" || fail "no renewal"
client "$PASS" "host=$ALIAS dbname=appdb user=postgres sslmode=verify-full sslrootcert=/root.crt" 'select 1' >/dev/null \
  && pass "previously pinned root.crt still verifies" || fail "pinned root broke after renewal"

echo "== guard rails"
docker run --rm -e POSTGRES_PASSWORD=x -e RAILWAY_ENVIRONMENT=test -e RAILWAY_VOLUME_MOUNT_PATH=/data "$IMAGE" >/dev/null 2>&1 \
  && fail "booted with the wrong Railway volume path" || pass "wrong Railway volume path refused"
docker run --rm -e POSTGRES_PASSWORD=x -e PGDATA=/tmp/pg "$IMAGE" >/dev/null 2>&1 \
  && fail "booted with PGDATA off the volume" || pass "PGDATA outside the volume refused"

echo "== logs"
LID="$ID-logs"
docker run -d --name "$LID" -e POSTGRES_PASSWORD=x -e LOG_TO_STDOUT=true "$IMAGE" >/dev/null
for _ in $(seq 1 60); do [ "$(docker inspect -f '{{.State.Health.Status}}' "$LID")" = healthy ] && break; sleep 1; done
ERRS="$(docker logs "$LID" 2>&1 >/dev/null)"; OUTS="$(docker logs "$LID" 2>/dev/null)"
docker rm -f "$LID" >/dev/null
if grep -q 'LOG:' <<<"$ERRS" || ! grep -q 'ready to accept connections' <<<"$OUTS"; then fail "LOG_TO_STDOUT did not move the server log to stdout"; else pass "LOG_TO_STDOUT=true sends the server log to stdout"; fi

echo "All tests passed."
