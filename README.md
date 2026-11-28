# postgres-pgrust

[![Build, test and publish](https://github.com/claretnnamocha/postgres-pgrust/actions/workflows/publish.yml/badge.svg)](https://github.com/claretnnamocha/postgres-pgrust/actions/workflows/publish.yml)
[![Image](https://img.shields.io/badge/ghcr.io-postgres--pgrust-2496ED?logo=docker&logoColor=white)](https://github.com/claretnnamocha/postgres-pgrust/pkgs/container/postgres-pgrust)
[![Engine: pgrust](https://img.shields.io/badge/engine-pgrust-e0794a)](https://github.com/malisper/pgrust)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/postgresql-pgrust?referralCode=wHB6R1&utm_medium=integration&utm_source=template&utm_campaign=postgresql-pgrust)

PostgreSQL for [Railway](https://railway.com), powered by [pgrust](https://github.com/malisper/pgrust), the Rust rewrite of Postgres. It aims to give the same experience as Railway's built-in Postgres (Database tab, Stats, Config, Connect, Backups), with pgrust as the engine and SSL on out of the box.

A community template, modeled on Railway's [postgres-ssl](https://github.com/railwayapp-templates/postgres-ssl). Not affiliated with the pgrust authors or Railway.

> **pgrust is experimental.** Its authors say it is not production ready. Use it for side projects, experiments and benchmarking, and keep stock Postgres as the source of truth for data you cannot lose.

## What you get

- The upstream `malisper/pgrust` image, unchanged underneath: same `POSTGRES_*` env vars, same `/docker-entrypoint-initdb.d` behaviour as the official `postgres` image.
- Self-signed x509v3 certificates generated on first boot and stored on the volume (`/var/lib/postgresql/data/certs`).
- `ssl=on` passed to the server on every boot (TLS 1.3 by default). Plain connections still work, like Railway's template.
- Automatic renewal: when the server certificate is within 30 days of expiry it is re-signed on the next boot. The root CA is kept, so clients that pinned `root.crt` keep working.
- `sslmode=verify-full` support: the certificate covers `localhost`, `127.0.0.1`, `RAILWAY_PRIVATE_DOMAIN`, `RAILWAY_TCP_PROXY_DOMAIN` and anything in `SSL_EXTRA_SANS`.
- Guard rails: refuses to boot if the Railway volume is mounted in the wrong place or `PGDATA` is not on the volume, and waits for an overlapping old container to release the volume during redeploys.
- Railway's server defaults: `pg_stat_statements` preloaded (the Stats tab's Query Statistics needs it) and `max_connections` of 500 for PgBouncer, capped to what the container's open-file limit allows. Settings you change with `ALTER SYSTEM` always win.
- Point-in-time recovery with pgBackRest, using the same `WAL_ARCHIVE_*` / `WAL_RECOVER_FROM_*` variables and the same scripts as Railway's own Postgres image. Off until you set the variables. See [Point-in-time recovery](#point-in-time-recovery).
- `tini` as PID 1 for clean shutdowns, plus a Docker `HEALTHCHECK`.

## Quick start

```bash
docker build -t postgres-pgrust .
docker run -d --name pgrust -e POSTGRES_PASSWORD=secret -p 5432:5432 \
  -v pgrust-data:/var/lib/postgresql/data postgres-pgrust

psql "postgresql://postgres:secret@localhost:5432/postgres?sslmode=require"
```

Or `docker compose up -d` with the included `docker-compose.yml`.

To verify the server fully, copy the root CA out and point your client at it:

```bash
docker cp pgrust:/var/lib/postgresql/data/certs/root.crt .
psql "host=localhost user=postgres sslmode=verify-full sslrootcert=root.crt"
```

## Environment variables

| Variable | Default | Purpose |
|---|---|---|
| `POSTGRES_PASSWORD` | (required) | Superuser password. `POSTGRES_PASSWORD_FILE` also works. |
| `POSTGRES_USER` | `postgres` | Superuser name. |
| `POSTGRES_DB` | value of `POSTGRES_USER` | Database created on first boot. |
| `POSTGRES_INITDB_ARGS`, `POSTGRES_HOST_AUTH_METHOD` | | Same as the official image. |
| `PGDATA` | `/var/lib/postgresql/data/pgdata` | Must be a subdirectory of `/var/lib/postgresql/data`. |
| `SSL_CERT_DAYS` | `820` | Server certificate lifetime in days. The root CA gets twice this. |
| `SSL_EXTRA_SANS` | | Extra subjectAltNames, comma separated, e.g. `DNS:db.example.com,IP:10.0.0.5`. |
| `PG_MAX_CONNECTIONS` | `500`, capped to what fits | Overrides `max_connections`, including a stored `ALTER SYSTEM` value. pgrust runs as one process and needs about 70 open files per connection, so the image raises the open-file limit and caps the default to what the container allows. |
| `LOG_TO_STDOUT` | unset | `true` sends the server log to stdout, so platforms that read stderr as errors (Railway) show routine lines as info. |
| `RUNTIME_LOCK_WAIT_SECONDS` | `300` | How long to wait for an overlapping container to release the volume. |

Certificates are only generated when missing or invalid, so changing `SSL_EXTRA_SANS` on an existing volume needs a regeneration: delete `/var/lib/postgresql/data/certs/server.crt` and restart.

## Image tags

Published to `ghcr.io/claretnnamocha/postgres-pgrust` (multi-arch, amd64 + arm64, rebuilt weekly). Tags lead with the Postgres version pgrust is compatible with, which is what Railway's Version panel and update notices read.

| Tag | Moves? | Contents | Use |
|---|---|---|---|
| `18` | Yes | Newest stable pgrust for Postgres 18 | Recommended (the Railway template uses this) |
| `18.6` | Yes | Newest stable pgrust compatible with Postgres 18.6 | Stay on one Postgres minor |
| `18.6-pgrust0.3` | No | Exactly pgrust 0.3 | Pin an exact build |
| `pgrust-0.3` | No | Same as above, named by pgrust version | Pin by pgrust version |
| `latest` | Yes | Same as `18` | Convenience |
| `pgrust-0.4-beta` | No | pgrust's beta channel | Try upcoming releases. Never offered as an update. |

When pgrust ships a release, add it to the matrix in `.github/workflows/publish.yml`; the Postgres version in the tags is read from the image automatically. To build a specific pgrust version locally: `docker build --build-arg PGRUST_VERSION=v0.4-beta -t postgres-pgrust:beta .`

Images published before this scheme (`v0.3`, `v0.4-beta`) stay available but are no longer updated.

## Deploying on Railway

**One click:** [![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/postgresql-pgrust?referralCode=wHB6R1&utm_medium=integration&utm_source=template&utm_campaign=postgresql-pgrust)

The template creates a service named **pgrust** with pgrust's icon, a volume at `/var/lib/postgresql/data`, all variables and SSL, private by default like Railway's Postgres. Connect other services with `${{pgrust.DATABASE_URL}}`; use **Connect > Public Network > Add Public Access** to expose it.

Railway turns on its database dashboard by recognising the image (the image name contains `postgres`), so you get the same **Database** tab as Railway's own Postgres: Data, Stats, Config and Connect, plus Backups, Metrics and Console. Verified on a live Railway deploy:

| Dashboard feature | Status on Railway |
|---|---|
| Data: tables, rows, SQL box, + New Table | Works |
| Stats: connections (`x / 500`), cache hit, sizes, vacuum and index health | Works |
| Stats: Query Statistics "Enable" | Works (`pg_stat_statements` is preloaded) |
| Config: Regenerate password | Works (Railway redeploys, apps reconnect with the new password) |
| Config: Extensions install / uninstall | Works, 49 bundled including `vector`, `pg_trgm`, `pgcrypto`, `uuid-ossp` |
| Connect: private network, public network, `railway connect` | Works with `sslmode=require` and `verify-full` |
| Backups, Metrics, Console | Works (volume and container level) |
| Point-in-time recovery | Works by setting variables yourself (below). Railway's **Enable PITR** button is only offered on Railway-built images |
| Config: High Availability, in-place major upgrades | **Not available.** Railway only offers these on its own Postgres images |

> **Do not click "Stage postgres-ssl:18"** in the Config tab unless you mean to leave pgrust. Railway offers it next to High Availability and Version; it swaps your service to Railway's stock Postgres image.

### Manual setup

1. In Railway: **New > Docker Image** > `ghcr.io/claretnnamocha/postgres-pgrust:18`, and name the service `pgrust`.
2. Add a volume mounted at **`/var/lib/postgresql/data`** (the image refuses to boot otherwise).
3. Paste these into **Variables > Raw Editor**. They are Railway's Postgres variables, plus `LOG_TO_STDOUT` so routine log lines are not shown as errors:

   ```
   DATABASE_URL="postgresql://${{PGUSER}}:${{POSTGRES_PASSWORD}}@${{RAILWAY_PRIVATE_DOMAIN}}:5432/${{PGDATABASE}}"
   PGDATA="/var/lib/postgresql/data/pgdata"
   PGDATABASE="${{POSTGRES_DB}}"
   PGHOST="${{RAILWAY_PRIVATE_DOMAIN}}"
   PGPASSWORD="${{POSTGRES_PASSWORD}}"
   PGPORT="5432"
   PGUSER="${{POSTGRES_USER}}"
   POSTGRES_DB="railway"
   POSTGRES_PASSWORD="${{ secret(32, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789") }}"
   POSTGRES_USER="postgres"
   RAILWAY_DEPLOYMENT_DRAINING_SECONDS="60"
   SSL_CERT_DAYS="820"
   LOG_TO_STDOUT="true"
   ```

4. Optional: right-click the service > **Config > Icon** and use `https://raw.githubusercontent.com/claretnnamocha/postgres-pgrust/main/docs/assets/pgrust-icon-512.png`.
5. Other services connect with `${{pgrust.DATABASE_URL}}`. **Public Access** under Networking adds a TCP proxy and `DATABASE_PUBLIC_URL`; the server certificate covers that domain too.

### Point-in-time recovery

The image carries Railway's own point-in-time recovery code (copied from [postgres-ssl](https://github.com/railwayapp-templates/postgres-ssl), MIT), so it answers the same variables as Railway's Postgres. Railway's **Backups > Enable PITR** button only appears for Railway-built images, so set the variables yourself:

1. In the project, **New > Bucket** and name it `pgrust-PITR`.
2. Add these to the pgrust service and deploy:

   ```
   WAL_ARCHIVE_BUCKET="${{pgrust-PITR.BUCKET}}"
   WAL_ARCHIVE_KEY="${{pgrust-PITR.ACCESS_KEY_ID}}"
   WAL_ARCHIVE_SECRET="${{pgrust-PITR.SECRET_ACCESS_KEY}}"
   WAL_ARCHIVE_REGION="${{pgrust-PITR.REGION}}"
   WAL_ARCHIVE_ENDPOINT="${{pgrust-PITR.ENDPOINT}}"
   ```

   WAL is archived continuously and a background watcher takes the first full backup once archiving is healthy (within about 10 minutes), then a full backup weekly and a differential daily, keeping the last 4 fulls (about 4 weeks). The archive lives under `/pgbackrest/cluster-<system id>` in the bucket; the service logs it as `using repo1-path=...`.

3. **To restore**, create a new service from the same image with its own empty volume at `/var/lib/postgresql/data`, the usual Postgres variables (copy them from the source service), and:

   ```
   WAL_RECOVER_FROM_BUCKET="${{pgrust-PITR.BUCKET}}"
   WAL_RECOVER_FROM_KEY="${{pgrust-PITR.ACCESS_KEY_ID}}"
   WAL_RECOVER_FROM_SECRET="${{pgrust-PITR.SECRET_ACCESS_KEY}}"
   WAL_RECOVER_FROM_REGION="${{pgrust-PITR.REGION}}"
   WAL_RECOVER_FROM_ENDPOINT="${{pgrust-PITR.ENDPOINT}}"
   WAL_RECOVER_FROM_PATH="/pgbackrest/cluster-<system id>"
   POSTGRES_RECOVERY_TARGET_TIME="2026-11-28 23:13:05+00"
   ```

   On first boot it restores the newest base backup before the target, replays WAL up to it, and promotes. The source is never touched; point your apps at the restored service when you are happy with it. The window starts at the first full backup, so you cannot restore to a time before PITR was turned on.

pgrust note: pgrust keeps a relation cache in `pg_internal.init.pgrust` files that pgBackRest does not recognise. They are left out of every backup (pgrust rebuilds them), otherwise pgBackRest would flag them and refuse to restore. Tested end to end on Railway with a real bucket, and in CI against both pgrust versions (`test/pitr.sh`).

### Connection pooling with PgBouncer

Railway's [PgBouncer template](https://railway.com/deploy/OpUzwe) works in front of pgrust. Its variables expect a service named `Postgres`, so point them at `pgrust` instead:

```
POSTGRESQL_HOST="${{pgrust.RAILWAY_PRIVATE_DOMAIN}}"
POSTGRESQL_DATABASE="${{pgrust.PGDATABASE}}"
POSTGRESQL_USERNAME="${{pgrust.PGUSER}}"
POSTGRESQL_PASSWORD="${{pgrust.PGPASSWORD}}"
PGBOUNCER_SERVER_TLS_SSLMODE="require"
```

`PGBOUNCER_SERVER_TLS_SSLMODE=require` keeps the PgBouncer to pgrust hop encrypted. Apps then connect with `${{PgBouncer.DATABASE_URL}}`. Tested on Railway with `PGBOUNCER_POOL_MODE=transaction`: queries, DDL, rollbacks, the PgBouncer admin console, and a 60-client pgbench run held to 20 pgrust connections with no failed transactions.

## Known limitations (from pgrust upstream)

- Not production ready, and on-disk formats may change between pgrust releases. Take `pg_dump` backups before upgrading the pgrust tag.
- Only the extensions bundled with pgrust are available (49, including `vector`, `pgcrypto`, `pg_trgm` and `pg_stat_statements`). Other C extensions such as PostGIS or pgaudit cannot be loaded; there is no stable extension ABI yet.
- PL/Python, PL/Perl and PL/Tcl are not ported.
- High Availability and Railway's major-version upgrade jobs are not included. Point-in-time recovery is included, but Railway's dashboard button for it is not available (see above).

## Testing

```bash
docker build -t postgres-pgrust:test .
test/e2e.sh postgres-pgrust:test
```

The test boots the image on a private network and checks TLS, `verify-full`, password auth, the Railway dashboard operations, persistence across restarts, certificate renewal, the guard rails and log routing. CI runs it before every publish.

## License

The scripts in this repo are [MIT](LICENSE). The published image contains pgrust (AGPL-3.0) and the PostgreSQL client tools (PostgreSQL License); see [NOTICE](NOTICE).

See also: [CONTRIBUTING](CONTRIBUTING.md) · [SECURITY](SECURITY.md) · [Railway parity checklist](docs/PARITY.md)
