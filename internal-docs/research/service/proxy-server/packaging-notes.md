# proxy-server Packaging Notes

## Frontend reproducibility probe

The upstream `console/package.json` has no lockfile. A clean `npm ci` cannot
work as documented. A local pnpm probe was run instead because this project
standardizes on pnpm.

Initial result:

```text
ERR_PNPM_IGNORED_BUILDS
Ignored build scripts: esbuild@0.28.2
```

This is pnpm's dependency build-script protection. The correct remediation is
to explicitly allow only required build scripts through pnpm's current
configuration mechanism, not to disable script protections globally.

For pnpm 12.x, the legacy `package.json` `pnpm.onlyBuiltDependencies` field is
ignored. The validated configuration is a `pnpm-workspace.yaml` file beside
the console `package.json`:

```yaml
allowBuilds:
  esbuild: true
```

With that file present, `pnpm install --frozen-lockfile` and `pnpm run build`
succeed. The production build emits a single `dist/index.html` of about 674 KB
(342 KB gzip).

## Docker design constraints

A multi-stage Dockerfile is required:

1. **Source stage**: fetch or copy upstream source pinned to
   `b268b7419313b83d1b26f473ab478b2e54b5b63d`, preferably with archive hash
   verification.
2. **Frontend build stage**: Node 22+, corepack/pnpm, deterministic lockfile,
   explicit esbuild build-script approval, `pnpm run build`.
3. **Runtime stage**: Python 3.12 slim, copy only required backend files and
   built `console/dist/index.html`, create non-root user, mount `/app/data`.

## Process design options

Preferred initial shape:

- one image;
- three containers sharing the data volume:
  - API (`api.py`)
  - console (`console.py`)
  - scheduler loop (`scheduler.py run` every 15 minutes)

This keeps process lifecycles simple and lets Ansible restart/health-check
network-facing containers independently from the scheduler.

## Hardening patch requirements

The build should include a small auditable patch layer rather than broad
runtime sed mutation:

- disable `/api/check` or reject non-public targets;
- clamp `/grab` concurrency/limits where practical;
- optional security headers if they can be added without breaking the UI;
- avoid changing collector semantics unless required.

Any patch must be small enough to review in the infrahub repository and must
be documented with upstream commit and rationale.
