# postgres-pgrust

[![Build, test and publish](https://github.com/claretnnamocha/postgres-pgrust/actions/workflows/publish.yml/badge.svg)](https://github.com/claretnnamocha/postgres-pgrust/actions/workflows/publish.yml)
[![Image](https://img.shields.io/badge/ghcr.io-postgres--pgrust-2496ED?logo=docker&logoColor=white)](https://github.com/claretnnamocha/postgres-pgrust/pkgs/container/postgres-pgrust)
[![Engine: pgrust](https://img.shields.io/badge/engine-pgrust-e0794a)](https://github.com/malisper/pgrust)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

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

The goal is the same experience as Railway's own Postgres: the elephant service card, the **Database** tab (Data, Stats, Config with password regeneration, Connect), Backups, Metrics and Console, with pgrust as the engine.

Railway turns on its database dashboard by detecting the service's source image, so the image name deliberately contains `postgres`.

1. Push this repo to GitHub. The workflow publishes `ghcr.io/claretnnamocha/postgres-pgrust`. Make the package public so Railway can pull it.
2. In Railway: **New > Docker Image** > `ghcr.io/claretnnamocha/postgres-pgrust:18`.
3. Add a volume mounted at **`/var/lib/postgresql/data`**.
4. Paste these into **Variables > Raw Editor**. They are the same 12 variables Railway's Postgres template sets:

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
   ```

   Enabling **Public Access** under Networking adds a TCP proxy and `DATABASE_PUBLIC_URL`, exactly like the stock template. The server certificate includes the proxy domain, so `sslmode=verify-full` works there too.
5. Turn the project into a template (project settings > **Create Template**), then publish it from your workspace's Templates page.

What the image does to support each dashboard feature, all covered by `test/e2e.sh`:

| Dashboard feature | What it needs from the engine | Status |
|---|---|---|
| Data tab (tables, rows, SQL box, New Table) | `information_schema`, `pg_catalog`, DML/DDL | Works |
| Stats | `pg_database_size`, `pg_stat_*` | Works |
| Config > Regenerate password | `ALTER USER ... PASSWORD`, SCRAM auth | Works: old password rejected, new accepted |
| Extensions | `pg_available_extensions`, `CREATE EXTENSION` | 49 bundled, including `vector`, `pg_trgm`, `pgcrypto`, `uuid-ossp` |
| Connect (private, public, `railway connect`) | Postgres wire protocol + TLS | Works with `sslmode=require` and `verify-full` |
| Backups, Metrics, Console | Volume and container level | Engine-independent |

Not carried over: the "Minor Update Available / Upgrade to 18.x" banner is specific to Railway's own image, and pgBackRest point-in-time recovery is not included.

## Known limitations (from pgrust upstream)

- Not production ready, and on-disk formats may change between pgrust releases. Take `pg_dump` backups before upgrading the pgrust tag.
- C extensions (pgvector, PostGIS, pgaudit, ...) do not work; there is no stable extension ABI. Bundled contrib modules such as `pgcrypto` and `pg_stat_statements` do.
- PL/Python, PL/Perl and PL/Tcl are not ported.
- This template does not include Railway's pgBackRest WAL archiving, point-in-time recovery or major-version upgrade jobs.

## Testing

```bash
docker build -t postgres-pgrust:test .
test/e2e.sh postgres-pgrust:test
```

The test boots the image on a private network and checks TLS, `verify-full`, password auth, persistence across restarts, certificate renewal and the guard rails. CI runs it before every publish.

## License

The scripts in this repo are [MIT](LICENSE). The published image contains pgrust (AGPL-3.0) and the PostgreSQL client tools (PostgreSQL License); see [NOTICE](NOTICE).

See also: [CONTRIBUTING](CONTRIBUTING.md) · [SECURITY](SECURITY.md) · [Railway parity checklist](docs/PARITY.md)
