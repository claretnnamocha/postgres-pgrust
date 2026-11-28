# Throwaway S3-compatible endpoint for test/pitr.sh: Moto served by gunicorn
# over HTTPS (pgBackRest only speaks TLS to S3). Test-only, never shipped.
ARG BASE=python:3.12-slim
FROM ${BASE}
RUN set -eux; \
    (command -v pip >/dev/null || (apt-get update && apt-get install -y --no-install-recommends python3-pip && rm -rf /var/lib/apt/lists/*)); \
    (command -v openssl >/dev/null || (apt-get update && apt-get install -y --no-install-recommends openssl && rm -rf /var/lib/apt/lists/*)); \
    pip install --no-cache-dir --break-system-packages "moto[server]==5.*" "gunicorn==23.*" 2>/dev/null \
      || pip install --no-cache-dir "moto[server]==5.*" "gunicorn==23.*"; \
    openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=s3 -keyout /key.pem -out /cert.pem
RUN printf 'from moto.server import DomainDispatcherApplication, create_backend_app\napp = DomainDispatcherApplication(create_backend_app)\n' > /s3app.py
EXPOSE 9000
ENTRYPOINT []
CMD ["gunicorn", "--chdir", "/", "-b", "0.0.0.0:9000", "-w", "1", "--threads", "8", "--keep-alive", "30", "--certfile", "/cert.pem", "--keyfile", "/key.pem", "s3app:app"]
