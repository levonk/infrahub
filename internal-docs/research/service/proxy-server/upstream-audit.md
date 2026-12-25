# samiahraf/proxy-server Upstream Audit

Audit date: 2026-12-24
Upstream: https://github.com/samiahraf/proxy-server
Pinned commit: `b268b7419313b83d1b26f473ab478b2e54b5b63d`
License: MIT

## Repository risk profile

The repository was created on 2026-12-21 and is only days old. It is a
single-author project with no tests, no CI, no release history, and no Docker
packaging. Its rapid star count is not a substitute for maintenance history or
independent review. The Python core is small enough to audit manually, and no
obviously malicious behavior was found in the pinned checkout, but provenance
risk remains material.

## Architecture

The system is a set of stdlib-only Python scripts sharing
`data/proxydb.sqlite` in WAL mode:

| Component | Role |
|---|---|
| `pipeline.py` | One-shot scrape/extract/dedupe of source lists into JSON/text pool files |
| `scheduler.py` | Cadence-aware source refresher; also invokes checker sync/recheck batches |
| `checker.py` | TCP connect validation followed by real HTTP validation through candidate proxies |
| `api.py` | GET-only REST API: `/proxies`, `/grab`, `/dead`, `/stats` |
| `web.py` | Inline HTML operator dashboard plus API/action routes |
| `console.py` | Serves the built React console through the same `web.py` handlers |
| `filters.py` | Offline CLI filtering utility |

The React console does not replace the collector, database, or backend. It is
a UI layer served through the same Python routes.

## Dependencies

- Python: no third-party packages; requires Python 3.11+.
- React console: React/Vite/TypeScript dependency tree.
- Upstream has **no npm or pnpm lockfile** even though its documentation says
  `npm ci`, which would fail in a clean checkout.

The Python runtime is therefore simple, but the selected React console makes a
locally generated deterministic JavaScript lockfile mandatory.

## Runtime and storage

Persistent state lives under `data/`:

- `proxydb.sqlite` plus WAL sidecars
- raw source cache under `data/raw/`
- full and filtered proxy pool JSON/text exports
- source schedule state and learned update intervals
- action logs

The initial scrape claims roughly 5.7M raw entries and about 660k unique
proxies. Raw cache and database churn can be substantial. This is not a
stateless service and must use a persistent volume.

## Egress behavior

The service intentionally performs high-volume untrusted egress:

- fetches roughly 544 configured source URLs, mostly GitHub raw files and
  public proxy-list APIs/sites;
- TCP-connects to large numbers of arbitrary global IP addresses;
- performs HTTP/SOCKS validation through proxies against hard-coded
  `http://ip-api.com/json?fields=status,countryCode,query`.

To network observers this can resemble scanning or abuse. It must not share an
important egress identity without explicit acceptance, and its network/log
behavior must be monitored.

## API and dashboard ports

- API default: `127.0.0.1:8899`
- Web dashboard default: `127.0.0.1:8901`
- Both accept `--host`, `--port`, and `--key`

Defaults are loopback-only, but production packaging must still avoid direct
host port publication. Traefik should be the only ingress path.

## Security findings

1. `--key` is compared as a query-string parameter. Query strings leak into
   browser history, logs, and monitoring unless redacted.
2. `/api/check?target=host:port` accepts arbitrary targets and can become an
   internal port-scanning/SSRF oracle. Scraped proxies are validated as global
   IPs, but this manual target path is not equivalently constrained.
3. `/grab` can trigger high-concurrency verification work per request and has
   no robust service-level concurrency or rate limiting.
4. `/action/rescrape` and `/action/check` spawn background jobs. They are
   key-gated only and need stronger perimeter protection.
5. `ThreadingHTTPServer` is not production-grade ingress and must sit behind
   Traefik.
6. The React dependency tree has no upstream lockfile.
7. No tests or CI exist upstream.

## Docker feasibility

The Python core is easy to containerize because it uses only the standard
library. A multi-stage image is required because the React console needs a
Node build stage. Runtime should be `python:3.12-slim` or equivalent, run as a
non-root user, and mount `/app/data` as a persistent volume.

A scheduler loop or companion container must run `scheduler.py run` every 15
minutes. The API and console can run as separate containers sharing the data
volume.

## Verdict

**Adapt, do not adopt as-is.** The design is useful and the small stdlib core
is auditable, but deployment requires local packaging, deterministic frontend
dependencies, reverse-proxy authentication, endpoint restrictions, resource
limits, and careful placement.
