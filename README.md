# pgrust-ssl

A ready-to-deploy [pgrust](https://github.com/malisper/pgrust) image (PostgreSQL rewritten in Rust) with SSL turned on out of the box. Modeled on Railway's [postgres-ssl](https://github.com/railwayapp-templates/postgres-ssl) template.

> **pgrust is experimental.** Its authors say it is not production ready. Use it for side projects, experiments and benchmarking, and keep stock Postgres as the source of truth for data you cannot lose.

## What you get

- The upstream `malisper/pgrust` image, unchanged underneath: same `POSTGRES_*` env vars, same `/docker-entrypoint-initdb.d` behaviour as the official `postgres` image.
- Self-signed x509v3 certificates generated on first boot and stored on the volume (`/var/lib/postgresql/data/certs`).
- `ssl=on` passed to the server on every boot (TLS 1.3 by default). Plain connections still work, like Railway's template.
- Automatic renewal: when the server certificate is within 30 days of expiry it is re-signed on the next boot. The root CA is kept, so clients that pinned `root.crt` keep working.
- `sslmode=verify-full` support: the certificate covers `localhost`, `127.0.0.1`, `RAILWAY_PRIVATE_DOMAIN`, `RAILWAY_TCP_PROXY_DOMAIN` and anything in `SSL_EXTRA_SANS`.
- Guard rails: refuses to boot if the Railway volume is mounted in the wrong place or `PGDATA` is not on the volume, and waits for an overlapping old container to release the volume during redeploys.
- `tini` as PID 1 for clean shutdowns, plus a Docker `HEALTHCHECK`.

## Quick start

```bash
docker build -t pgrust-ssl .
docker run -d --name pgrust -e POSTGRES_PASSWORD=secret -p 5432:5432 \
  -v pgrust-data:/var/lib/postgresql/data pgrust-ssl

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
| `RUNTIME_LOCK_WAIT_SECONDS` | `300` | How long to wait for an overlapping container to release the volume. |

Certificates are only generated when missing or invalid, so changing `SSL_EXTRA_SANS` on an existing volume needs a regeneration: delete `/var/lib/postgresql/data/certs/server.crt` and restart.

## Image tags

Published to GHCR by `.github/workflows/publish.yml` (multi-arch, amd64 + arm64, rebuilt weekly):

| Tag | pgrust base |
|---|---|
| `latest`, `v0.3` | `malisper/pgrust:v0.3` |
| `v0.4-beta` | `malisper/pgrust:v0.4-beta` |

Add a row to the workflow matrix when pgrust ships a new release. To build against a specific version locally: `docker build --build-arg PGRUST_VERSION=v0.4-beta -t pgrust-ssl:v0.4-beta .`

## Deploying on Railway

1. Push this repo to GitHub. The workflow publishes `ghcr.io/<you>/pgrust-ssl`. Make the package public in GitHub so Railway can pull it.
2. In Railway, create a service from the Docker image `ghcr.io/<you>/pgrust-ssl:latest`.
3. Add a volume mounted at **`/var/lib/postgresql/data`** (the image refuses to boot otherwise).
4. Set variables:

   ```
   POSTGRES_USER=postgres
   POSTGRES_PASSWORD=${{secret(32)}}
   POSTGRES_DB=railway
   PGDATA=/var/lib/postgresql/data/pgdata
   DATABASE_URL=postgresql://${{POSTGRES_USER}}:${{POSTGRES_PASSWORD}}@${{RAILWAY_PRIVATE_DOMAIN}}:5432/${{POSTGRES_DB}}
   DATABASE_PUBLIC_URL=postgresql://${{POSTGRES_USER}}:${{POSTGRES_PASSWORD}}@${{RAILWAY_TCP_PROXY_DOMAIN}}:${{RAILWAY_TCP_PROXY_PORT}}/${{POSTGRES_DB}}?sslmode=require
   ```

5. For public access, enable a TCP proxy on port `5432` under Networking.
6. To turn it into a one-click template, open the project's settings and choose "Create Template". The variables, volume and TCP proxy carry over.

## Known limitations (from pgrust upstream)

- Not production ready, and on-disk formats may change between pgrust releases. Take `pg_dump` backups before upgrading the pgrust tag.
- C extensions (pgvector, PostGIS, pgaudit, ...) do not work; there is no stable extension ABI. Bundled contrib modules such as `pgcrypto` and `pg_stat_statements` do.
- PL/Python, PL/Perl and PL/Tcl are not ported.
- This template does not include Railway's pgBackRest WAL archiving, point-in-time recovery or major-version upgrade jobs.

## Testing

```bash
docker build -t pgrust-ssl:test .
test/e2e.sh pgrust-ssl:test
```

The test boots the image on a private network and checks TLS, `verify-full`, password auth, persistence across restarts, certificate renewal and the guard rails. CI runs it before every publish.

## License

The scripts in this repo are MIT. The resulting image contains pgrust, which is licensed AGPL-3.0, so images you distribute are subject to its terms.
