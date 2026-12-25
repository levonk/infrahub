# proxy-server Research Summary

## Decision

**Adapt `samiahraf/proxy-server`**, pinned to commit
`b268b7419313b83d1b26f473ab478b2e54b5b63d`.

The service is functionally the best match for the requested capability:
broad public-proxy source coverage, real TCP+HTTP verification, a REST API,
and an operator dashboard. It is not safe to adopt unmodified because the
upstream project is very new, has no Dockerfile, no tests/CI, no JavaScript
lockfile, weak query-string authentication, and a manual proxy-check endpoint
that can become an internal network scanning oracle if exposed.

The implementation must therefore be a locally built, pinned, hardened image
rather than a direct upstream deployment.

## User decisions

- Target host: `dtop202311` LAN/Windows Docker host
- Exposure: Tailnet only
- Dashboard: React console
- Adoption approach: adapt `samiahraf/proxy-server`

## Required mitigations

1. Pin upstream source to commit `b268b7419313b83d1b26f473ab478b2e54b5b63d`.
2. Build a local multi-stage image; no unauthenticated or mutable upstream pull
   at runtime.
3. Use a deterministic pnpm lockfile for the React console.
4. Explicitly allow only required dependency build scripts (notably `esbuild`)
   using pnpm's current configuration mechanism.
5. Run as non-root with a persistent data volume on the approved replaceable-disk
   host (`dtop202311`).
6. Expose only through tailnet-reachable Traefik; do not publish host ports on
   LAN or public interfaces.
7. Put the UI/API behind SSO or another authenticating reverse proxy where the
   existing topology supports it, and still configure the application key.
8. Store the application key in the levonk vault; never commit it.
9. Disable or tightly restrict `/api/check` because it accepts an arbitrary
   `host:port` target and can scan internal networks.
10. Apply container memory/PID limits and monitor restarts/logs.
11. Treat egress as high-risk: the service intentionally connects to arbitrary
    global IP addresses and ports while validating proxies.

## Research files

- `upstream-audit.md` — architecture, runtime, dependency, storage, egress,
  and security audit of the pinned upstream checkout
- `alternatives.md` — comparison matrix and why alternatives were rejected
- `integration-notes.md` — infrahub placement, files, naming, ports, and
  deployment constraints
- `packaging-notes.md` — React/pnpm reproducibility findings and Docker design
  constraints
