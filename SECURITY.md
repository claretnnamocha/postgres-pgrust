# Security policy

## Reporting a vulnerability

Please do not open a public issue for security problems.

Report privately through GitHub: **Security > Report a vulnerability** on this repository. Include the image tag you are running, how it is deployed (Railway, Docker, other) and steps to reproduce.

You should get a response within 7 days.

## Scope

- **In scope:** this repository's scripts and image setup (certificate generation, boot wrapper, file permissions, default configuration, CI).
- **Upstream:** bugs in the database engine itself belong to [pgrust](https://github.com/malisper/pgrust/issues). If you are unsure, report here and we will route it.

## Supported versions

Only the newest image for each Postgres major tag (for example `:18`) receives fixes.
