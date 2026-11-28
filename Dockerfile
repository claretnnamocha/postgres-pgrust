# postgres-pgrust: pgrust (PostgreSQL rewritten in Rust) with SSL enabled out of the box.
#
# Modeled on railwayapp-templates/postgres-ssl. The upstream pgrust image is
# already a drop-in for the official postgres image (same env vars, same
# /docker-entrypoint-initdb.d semantics), so this image only adds:
#   * self-signed x509v3 certificates, generated on first boot and renewed
#     automatically when they are close to expiring
#   * ssl=on, passed to the server on every boot
#   * guard rails for Railway volume and PGDATA paths
ARG PGRUST_VERSION=v0.3
FROM malisper/pgrust:${PGRUST_VERSION}

# openssl generates the certificates. tini runs as PID 1 so the stop signal
# reaches the server and any zombie processes get reaped.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends openssl tini ca-certificates; \
    rm -rf /var/lib/apt/lists/*

COPY --chmod=755 init-ssl.sh /usr/local/bin/init-ssl.sh
COPY --chmod=755 wrapper.sh /usr/local/bin/wrapper.sh

# Keep the data directory one level below the volume mount. initdb refuses a
# non-empty directory, and the certs/ folder lives next to it on the volume.
ENV PGDATA=/var/lib/postgresql/data/pgdata

HEALTHCHECK --interval=10s --timeout=5s --start-period=30s --retries=5 \
    CMD pg_isready -h /var/run/postgresql -p "${PGPORT:-5432}" -U "${POSTGRES_USER:-postgres}" || exit 1

STOPSIGNAL SIGINT
EXPOSE 5432
ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/local/bin/wrapper.sh"]
CMD ["postgres", "-p", "5432"]
