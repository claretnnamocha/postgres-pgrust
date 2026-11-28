# Railway Postgres parity checklist

Goal: deploying this template should feel exactly like Railway's stock Postgres (same canvas card, same tabs, same panels), with pgrust as the engine.

Railway draws every panel itself. Our job is (a) to make Railway treat the service as Postgres and (b) to make sure pgrust answers every query and protocol each panel depends on. Everything marked **Tested** was run against `malisper/pgrust:v0.3` inside this image on 2026-11-28.

Legend: **Tested** = verified locally · **Fix** = needs a change in this image · **On Railway** = can only be confirmed on a live deploy · **Gated** = controlled by Railway, not by us

## Service panel tabs

| Tab | Depends on | Status |
|---|---|---|
| Deployments, Variables, Metrics, Console, Settings | Any service | Engine-independent |
| Backups | Volume snapshots | Engine-independent (volume level) |
| Database (Data, Stats, Config, Connect) | Railway detecting the service as Postgres | **On Railway**: detection is reported to be image-name based, so the image is named `postgres-pgrust` |

## Database > Data

| Panel element | Engine requirement | Status |
|---|---|---|
| Tables grid, search, refresh | `information_schema.tables`, `pg_class` | **Tested** |
| Table view: columns, types, defaults, PK/unique | `information_schema.columns`, `table_constraints`, `key_column_usage` | **Tested** |
| Row paging, counts | `LIMIT/OFFSET`, `count(*)` | **Tested** |
| Edit / delete rows | `UPDATE ... RETURNING`, `DELETE ... RETURNING` | **Tested** |
| SQL box | Arbitrary SQL over TLS | **Tested** |
| + New Table / add column | DDL | **Tested** |

## Database > Stats

| Panel element | Engine requirement | Status |
|---|---|---|
| Connections `x / 500`, Active, Idle, Idle in Txn | `pg_stat_activity.state`, `max_connections` | **Tested** (counts). **Fix**: 500 connections, see below |
| Cache Hit | `pg_stat_database.blks_hit / blks_read` | **Tested** (99.14%) |
| Query Statistics: Enable, list, reset | `pg_stat_statements` preloaded + `CREATE EXTENSION` + `pg_stat_statements_reset()` | **Tested**. **Fix**: preload by default like Railway's image |
| Database / Tables / Indexes / System / Other | `pg_database_size`, `pg_table_size`, `pg_indexes_size`, `pg_total_relation_size` | **Tested** |
| WAL | `pg_ls_waldir()` | **Tested** |
| Per-table Rows, Data, Indexes, Seq Scans, Idx Scans | `pg_stat_user_tables` | **Tested** (counters move) |
| Vacuum Health: dead rows, dead %, last vacuum, XID age | `n_dead_tup`, `last_vacuum`, `age(relfrozenxid)` | **Tested** (dead rows clear after VACUUM; autovacuum running) |
| Index Health: unused indexes | `pg_stat_user_indexes.idx_scan` | **Tested** |

## Database > Config

| Section | Engine requirement | Status |
|---|---|---|
| Connection: username, password | Variables | Engine-independent |
| Regenerate Password | `ALTER USER ... PASSWORD` + SCRAM | **Tested**: old password rejected, new accepted |
| High Availability: Convert to HA | Patroni + etcd + HAProxy, streaming replication | **Gated**: reportedly only shown for Railway's official images. Railway lets templates declare an HA companion (`haTemplateCode`), which needs a second published template. Engine side **Tested**: `pg_basebackup`, streaming standby, read-only standby, `pg_promote()` all work |
| Connection Pooling: Add PgBouncer | PgBouncer with SCRAM + TLS | **Tested** (PgBouncer 1.18, transaction pooling, `sslmode=require` to pgrust) |
| Version: "PostgreSQL 18 is the newest supported major" | Major read from the image tag | **Fix**: tag scheme must lead with `18` |
| Extensions: list, versions, descriptions, Install, Uninstall | `pg_available_extensions`, `CREATE/DROP EXTENSION` | **Tested**: 49 available incl. `vector` 0.8.5, `hstore`, `citext`, `pg_trgm`, `uuid-ossp`, `pgcrypto` |

## Connect modal

| Element | Status |
|---|---|
| Private Network: `${{ service.DATABASE_URL }}` reference | **Tested** with Railway's 12 variables (incl. `PGHOST` = private domain) |
| Public Network: Add Public Access, `DATABASE_PUBLIC_URL` | **Tested**: TLS + `verify-full` against the TCP proxy domain |
| `railway connect <service>` / `--tunnel-only` | Uses psql over the tunnel: **On Railway** |

## Settings > Source

| Element | Status |
|---|---|
| "Auto updates enabled" | Works for any ghcr.io / Docker Hub image |
| "Minor Update Available: Upgrade to 18.7" | Driven by semver tags in the registry. **Fix**: publish semver tags |

## Canvas card and icon

- Stock Postgres shows the elephant (`https://devicons.railway.app/postgres`).
- pgrust's own icon: orange monospace **p** (`#e0794a`) on a dark rounded square (`#0e1117`), from `pgrust.com/favicon.svg`. Copies in `docs/assets/`.
- Decision needed: elephant (identical to stock) or pgrust "p" (identifies the engine). The template's service icon is set when composing the template.

## Fixes to make in the image

1. **Preload `pg_stat_statements`** (Railway's image does this so the Stats tab works).
2. **`max_connections = 500`**, written to `postgresql.auto.conf` only if unset, like Railway's image. pgrust runs as one process and needs about 68 file descriptors per session, so 500 connections need about 37,500. At boot: raise the soft `nofile` limit to the hard limit, and if it is still too low, cap `max_connections` to what fits and log why. **On Railway**: check `ulimit -n` there.
3. **Tag scheme** that Railway can parse: lead with the Postgres-compatible major (`:18`), keep semver tags for update banners, and record the pgrust version in labels or an extra tag.
4. **Matching settings on replicas**: standbys must use the primary's `max_connections` (normal Postgres rule).

## Open questions to settle on a live Railway deploy

- Does the image name `postgres-pgrust` turn on the Database tab and elephant icon?
- Container `nofile` limit on Railway.
- Does "Add PgBouncer" attach to a non-official Postgres image?
- Is "Convert to HA" offered, or do we need the HA companion template route?
