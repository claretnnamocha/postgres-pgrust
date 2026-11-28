# postgres-pgrust: pgrust (PostgreSQL rewritten in Rust) with SSL enabled out of the box.
#
# Modeled on railwayapp-templates/postgres-ssl. The upstream pgrust image is
# already a drop-in for the official postgres image (same env vars, same
# /docker-entrypoint-initdb.d semantics), so this image only adds:
#   * self-signed x509v3 certificates, generated on first boot and renewed
#     automatically when they are close to expiring
#   * ssl=on, passed to the server on every boot
#   * Railway's server defaults: pg_stat_statements preloaded, and
#     max_connections 500 (capped to what the open-file limit allows)
#   * guard rails for Railway volume and PGDATA paths
ARG PGRUST_VERSION=v0.3
FROM malisper/pgrust:${PGRUST_VERSION}

# openssl generates the certificates. tini runs as PID 1 so the stop signal
# reaches the server and any zombie processes get reaped.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends openssl tini ca-certificates; \
    rm -rf /var/lib/apt/lists/*

# Point-in-time recovery: pgBackRest (from the PostgreSQL apt repository,
# because Debian's own build predates Postgres 18 support) and jq, which
# Railway's backup watcher uses. The scripts are Railway's own, so this image
# answers the same WAL_ARCHIVE_* / WAL_RECOVER_FROM_* contract. See pitr/.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends curl gnupg; \
    curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | gpg --dearmor -o /usr/share/keyrings/pgdg.gpg; \
    . /etc/os-release; \
    echo "deb [signed-by=/usr/share/keyrings/pgdg.gpg] https://apt.postgresql.org/pub/repos/apt ${VERSION_CODENAME}-pgdg main" > /etc/apt/sources.list.d/pgdg.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends pgbackrest jq; \
    apt-get purge -y --auto-remove curl gnupg; \
    rm -rf /var/lib/apt/lists/*; \
    pgbackrest version; \
    install -d -m 0750 -o postgres -g postgres /etc/pgbackrest

COPY --chmod=755 pitr/pg_controldata-shim.sh /usr/local/lib/pg_controldata-shim.sh
RUN command -v pg_controldata >/dev/null || ln -s /usr/local/lib/pg_controldata-shim.sh /usr/local/bin/pg_controldata
COPY --chmod=755 pitr/pitr.sh /usr/local/bin/pitr.sh
COPY --chmod=755 pitr/pgbackrest-env-wrapper.sh /usr/local/bin/pgbackrest
COPY --chmod=755 pitr/pgbackrest-archive-push-wrapper.sh /usr/local/bin/pgbackrest-archive-push-wrapper.sh
COPY --chmod=755 pitr/pgbackrest-backup-watcher.sh /usr/local/bin/pgbackrest-backup-watcher.sh
COPY --chmod=755 pitr/pgbackrest-init.sh /docker-entrypoint-initdb.d/99-pgbackrest-init.sh

COPY --chmod=755 init-ssl.sh /usr/local/bin/init-ssl.sh
COPY --chmod=755 wrapper.sh /usr/local/bin/wrapper.sh
COPY --chmod=755 pg-defaults.sh /usr/local/bin/pg-defaults.sh
COPY --chmod=755 pg-defaults.sh /docker-entrypoint-initdb.d/00-pg-defaults.sh

# Keep the data directory one level below the volume mount. initdb refuses a
# non-empty directory, and the certs/ folder lives next to it on the volume.
ENV PGDATA=/var/lib/postgresql/data/pgdata

HEALTHCHECK --interval=10s --timeout=5s --start-period=30s --retries=5 \
    CMD pg_isready -h /var/run/postgresql -p "${PGPORT:-5432}" -U "${POSTGRES_USER:-postgres}" || exit 1

STOPSIGNAL SIGINT
EXPOSE 5432
ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/local/bin/wrapper.sh"]
CMD ["postgres", "-p", "5432"]
