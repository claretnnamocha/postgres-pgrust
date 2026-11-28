# Contributing

Thanks for helping. Issues and pull requests are welcome.

## Development

Requirements: Docker with BuildKit.

```bash
docker build -t postgres-pgrust:test .
test/e2e.sh postgres-pgrust:test
```

The end-to-end test boots the image on a private network and checks TLS, `verify-full`, password auth, the Railway dashboard operations, persistence, certificate renewal and the guard rails. CI runs the same script, and it must pass before a change is merged.

## Guidelines

- Keep the image a thin layer over `malisper/pgrust`. Behaviour that belongs in the engine should go upstream.
- Any change to boot behaviour needs a matching check in `test/e2e.sh`.
- Shell scripts use `set -euo pipefail` and must pass `bash -n`.
- Keep `docs/PARITY.md` up to date when Railway dashboard behaviour changes.
- Squash merges only; write the PR title as the commit message.
