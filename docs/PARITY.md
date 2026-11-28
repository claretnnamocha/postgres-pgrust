# Railway Postgres parity checklist

Goal: deploying this template should feel exactly like Railway's stock Postgres (same canvas card, same tabs, same panels), with pgrust as the engine.

Railway draws every panel itself. Our job is (a) to make Railway treat the service as Postgres and (b) to make sure pgrust answers every query and protocol each panel depends on. Everything marked **Tested** was run against `malisper/pgrust:v0.3` inside this image on 2026-11-28.

Legend: **Tested** = verified locally · **Fix** = needs a change in this image · **On Railway** = can only be confirmed on a live deploy · **Gated** = controlled by Railway, not by us

## Service panel tabs

| Tab | Depends on | Status |
|---|---|---|
| Deployments, Variables, Metrics, Console, Settings | Any service | Engine-independent |
| Backups | Volume snapshots | Engine-independent (volume level) |
| Backups: point-in-time recovery | pgBackRest to a Railway Bucket via `WAL_ARCHIVE_*` / `WAL_RECOVER_FROM_*` / `POSTGRES_RECOVERY_TARGET_TIME` | **Tested live** with Railway's own scripts (MIT) and a real bucket: archive, watcher full backup, restore to a target time into a new service (exact rows, promoted on timeline 2, TLS, writes). The dashboard's Enable PITR button is **gated** to Railway-built images, so the variables are set by hand |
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
| Connections `x / 500`, Active, Idle, Idle in Txn | `pg_stat_activity.state`, `max_connections` | **Tested**. 500 when the open-file limit allows it, see below |
| Cache Hit | `pg_stat_database.blks_hit / blks_read` | **Tested** (99.14%) |
| Query Statistics: Enable, list, reset | `pg_stat_statements` preloaded + `CREATE EXTENSION` + `pg_stat_statements_reset()` | **Tested**, preloaded by default |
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
| Version: "PostgreSQL 18 is the newest supported major" | Major read from the image tag | Tags lead with `18` |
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
| "Minor Update Available: Upgrade to 18.7" | Driven by semver tags in the registry | `18.x` tags published |

## Canvas card and icon

- Decided: service name **pgrust** and pgrust's icon (orange monospace **p** on a dark rounded square, from `pgrust.com/favicon.svg`; copies in `docs/assets/`). Both are set in the Railway template, so every deploy gets them.
- Verified live: renaming the service and changing its icon does not affect the Database tab. Detection follows the image.

## Live Railway test (2026-11-28)

Deployed `ghcr.io/claretnnamocha/postgres-pgrust:18` in a throwaway project with Railway's variables, a volume and a TCP proxy.

| Check | Result |
|---|---|
| Database tab (Data, Stats, Config, Connect) | Shown: Railway detects the image as Postgres |
| Data: create table via SQL box, tables grid, row view | Works |
| Stats: `1 / 500`, cache hit, sizes, per-table scans, vacuum health | Works |
| Query Statistics "Enable" | Works ("pg_stat_statements extension installed successfully") |
| Regenerate password | Works (needs the account's 2FA; service redeploys, Data tab reconnects) |
| Extensions list, install, uninstall | Works (2 installed, 47 available) |
| Open-file limit | 1,048,576, so `max_connections` = 500 |
| Certificate SANs | localhost, private domain, TCP proxy domain |
| High Availability, in-place major upgrades | Gated to Railway-built images; offers "Stage postgres-ssl:18" (an engine swap) |
| Logs | Server log on stderr shows as errors; fixed with `LOG_TO_STDOUT=true` |
| Add PgBouncer | **Tested live** on Railway with the PgBouncer template (`OpUzwe`, PgBouncer 1.24.1): transaction pooling, `PGBOUNCER_SERVER_TLS_SSLMODE=require` (upstream `ssl=t`), admin console, DDL, rollback, 60-client pgbench held to 20 pgrust connections, 0 failed transactions |

## Template

Railway template [`postgresql-pgrust`](https://railway.com/deploy/postgresql-pgrust) (published to the marketplace under Storage as "PostgreSQL pgrust"): one service named **pgrust** with pgrust's icon, image `ghcr.io/claretnnamocha/postgres-pgrust:18`, a volume at `/var/lib/postgresql/data`, 13 described variables (Railway's Postgres set plus `LOG_TO_STDOUT`), no public proxy. Verified by deploying it into a fresh project: name, icon, volume, private domain, Database tab, SSL, 500 connections and info-level logs all present with no manual steps.
