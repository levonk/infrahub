# ProxyFarm image

ProxyFarm is the locally built, pinned packaging of
[`samiahraf/proxy-server`](https://github.com/samiahraf/proxy-server). It collects
and validates public proxies, stores state in SQLite, and serves a React operator
console plus a machine REST API.

## Build

The image source is intentionally self-contained apart from the pinned upstream
archive downloaded during the Docker build:

- upstream commit: `b268b7419313b83d1b26f473ab478b2e54b5b63d`
- archive SHA256: `9960d9a17a667353c8b8c10c520b41f6ca953c3ded29fb9e005b51b8b6e20653`
- console package manager: pnpm `12.30.1` through corepack
- committed lockfile: `pnpm-lock.yaml`
- approved dependency build scripts: only `esbuild`, in `pnpm-workspace.yaml`

The build fails closed if the archive digest changes. The console is installed
with `pnpm install --frozen-lockfile` and built with `pnpm run build` in a Node
22 build stage. The runtime stage is Python 3.12 slim.

Local validation build from this directory:

```bash
docker build -f docker/Dockerfile.proxyfarm -t localnet-proxy-proxyfarm .
```

The normal infrahub pipeline entry is `localnet-proxy-proxyfarm` in
`scripts/build-and-push-images.sh`. Do not build on deployment targets; build on
the build machine and distribute through the registry pipeline when a later
deployment story requires it.

## Runtime modes

One image supports three process modes. Extra arguments after the mode are
passed to the underlying upstream program.

### `console`

```bash
docker run --rm -v proxyfarm-data:/app/data localnet-proxy-proxyfarm console
```

Runs `console.py` on `0.0.0.0:8901`. `PROXYFARM_CONSOLE_PORT` overrides the
container port. `PROXYFARM_CONSOLE_KEY` optionally enables the upstream
query-string key. In the planned infrahub deployment the only ingress is the
Authelia-protected Traefik route, so the console key may be omitted there.

### `api`

```bash
docker run --rm -v proxyfarm-data:/app/data \
  -e PROXYFARM_API_KEY='<provided-at-runtime>' \
  localnet-proxy-proxyfarm api
```

Runs `api.py` on `0.0.0.0:8899`. `PROXYFARM_API_PORT` overrides the container
port. Machine deployments should provide the key through orchestration secrets
or vault-derived environment configuration; the image contains no key.

### `scheduler`

```bash
docker run --rm -v proxyfarm-data:/app/data localnet-proxy-proxyfarm scheduler
```

Runs `python -I scheduler.py run` immediately, then repeats it every 900
seconds. A failed scheduler pass exits nonzero so the container orchestrator can
surface and restart the failure.

All modes write persistent state under `/app/data`; mount one shared volume at
that path when the three containers must share the SQLite database and scrape
state. No direct host-port publishing is part of this image contract.

## Updating the upstream pin

1. Choose and review a new upstream commit.
2. Download `https://github.com/samiahraf/proxy-server/archive/<commit>.tar.gz`.
3. Compute its SHA256 and compare the source diff, especially `web.py` and the
   console dependency set.
4. Update `UPSTREAM_COMMIT` and `UPSTREAM_SHA256` in
   `docker/Dockerfile.proxyfarm`.
5. Regenerate `pnpm-lock.yaml` from the new upstream
   `console/package.json` using corepack/pnpm 12.30.1 or newer validated pnpm,
   keeping `pnpm-workspace.yaml` limited to `allowBuilds: { esbuild: true }`.
6. Re-validate that `patches/disable-api-check.patch` still applies cleanly and
   still disables active probing without broad behavior changes.
7. Build locally, run static validation, then use the normal registry pipeline
   in the deployment story that owns publication.

## Security posture

- Pinned source archive with fail-closed SHA256 verification.
- Deterministic frontend dependency installation using a committed lockfile.
- Only `esbuild` is allowed to run dependency build scripts.
- `/api/check` is patched to return HTTP 403 because upstream accepts arbitrary
  `host:port` targets and can be abused as an internal scanning oracle.
  The build normalizes `web.py` line endings to LF only so the committed
  unified patch remains small, readable, and portable across git checkouts.
- Runtime is Python 3.12 slim and runs as the non-root `proxyfarm` user.
- Only runtime-required Python files, source lists, the built console, the
  upstream license, and the entrypoint are copied into the final image.
- No secrets, client domains, host IP addresses, or client-specific deployment
  values are embedded in the image.
- The service intentionally connects to arbitrary public proxy endpoints while
  validating them. Treat egress as high risk and apply network/resource policy
  in the deployment layer.

Compose files are not used for infrahub deployment. Deployment is owned by
Ansible `community.docker` modules in a later story.
