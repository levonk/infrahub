---
feature_slug: proxy-server
created: 2026-12-24
completed:
last-activity: 2026-12-24
status: todo
tech_context:
  deploy_tool: ansible
  target_host: dtop202311
  target_region: nl
  image: localnet-proxy-proxyfarm
  runtime: python-3.12-slim
  frontend_builder: node-22-plus-pnpm
  upstream_commit: b268b7419313b83d1b26f473ab478b2e54b5b63d
  never_use: [docker compose, npm, npx, hardcoded IPs, hardcoded ports, plaintext secrets]
---

# Product Requirements Document: ProxyFarm proxy-server deployment

## Introduction / Overview

Deploy a hardened local adaptation of
[`samiahraf/proxy-server`](https://github.com/samiahraf/proxy-server), internally
named **ProxyFarm**, on `dtop202311` (Windows Docker Desktop, nl region).
ProxyFarm collects free public proxies from hundreds of sources, validates them
with TCP and real HTTP checks, stores results in SQLite, and serves a React
operator console plus machine REST API.

The upstream repository is pinned to commit
`b268b7419313b83d1b26f473ab478b2e54b5b63d`. It has no Dockerfile, tests, CI,
or JavaScript lockfile, so this feature must create a locally built,
reproducible, security-hardened deployment rather than pulling or running
upstream directly.

Research input: `internal-docs/research/service/proxy-server/`.

## Goals

- Build one pinned multi-stage container image containing:
  - upstream Python backend at the pinned commit;
  - React console built with pnpm from a deterministic lockfile;
  - a minimal reviewed hardening patch disabling `/api/check`.
- Run three containers on `dtop202311` from that image:
  - `localnet-proxyfarm-console` — React console/backend on container port 8901;
  - `localnet-proxyfarm-api` — REST API on container port 8899;
  - `localnet-proxyfarm-scheduler` — repeating scheduler, no ingress port.
- Share one persistent Docker data volume among the three containers.
- Expose only through Windows Traefik on tailnet-only nl domains:
  - `proxyfarm.nl.{{ infra_domain_base }}` → console, protected by Authelia;
  - `proxyfarm-api.nl.{{ infra_domain_base }}` → API, no Authelia because
    machine clients use the upstream application key.
- Do not publish direct host ports. Traefik reaches containers over
  `traefik-windows-network`; inter-container traffic uses a dedicated
  `proxyfarm-network`.
- Store the machine API key as `vault_proxyfarm_api_key` in the levonk vault.
- Register the service in the infrastructure catalog and regenerate both
  service catalogs.
- Provide deploy and validate playbooks plus just recipes.

## User stories

- As the operator, I open `https://proxyfarm.nl.levonk.com` from a tailnet
  device, authenticate through SSO, inspect source health, browse the pool,
  trigger rescrape/recheck jobs, and grab live-verified proxies.
- As a machine client, I call `https://proxyfarm-api.nl.levonk.com/grab` or
  `/proxies` with the vaulted key and receive fresh validated proxies.
- As the operator, I can redeploy the service idempotently with one just
  recipe and validate container health, routes, logs, and API response.

## Functional requirements

1. Pin upstream source to commit `b268b7419313b83d1b26f473ab478b2e54b5b63d`.
2. Fetch the upstream source archive during image build and verify SHA256
   `9960d9a17a667353c8b8c10c520b41f6ca953c3ded29fb9e005b51b8b6e20653`.
3. Build the React console with Node 22+ and pnpm; use a committed
   `pnpm-lock.yaml` and `pnpm-workspace.yaml` containing only:
   `allowBuilds: { esbuild: true }`.
4. Apply a small patch layer that disables `/api/check` because it accepts
   arbitrary `host:port` targets. Do not rewrite collector behavior broadly.
5. Runtime image must use Python 3.12 slim, run as non-root, copy only required
   backend/source files plus built console output, and use `/app/data` as the
   persistent data directory.
6. Scheduler container must invoke `scheduler.py run` immediately and then
   every 15 minutes. It must terminate nonzero if the loop fails unexpectedly.
7. API container must require the vaulted key. Console container may omit the
   upstream key because the only ingress is Authelia-protected Traefik.
8. All hostnames, ports, domains, networks, storage names, and secrets resolve
   through `infra_*`/`vault_*` variables. No hardcoded deployment values in
   playbooks or roles.
9. Register in `scripts/build-and-push-images.sh` and build for the target
   architecture using the existing registry pipeline.
10. Add Cloudflare DNS records following the existing nl CNAME pattern.
11. Add service catalog metadata with `source_repo`, ports, domains, health
    endpoint, and network information.

## Non-functional requirements

- **Security:** no direct host port publishing; console behind Authelia; API
  key vaulted; `no_log` on secret-bearing tasks; non-root runtime; no shell
  string interpolation of secrets; `/api/check` disabled.
- **Isolation:** dedicated `proxyfarm-network`; scheduler has no ingress;
  only console/API join `traefik-windows-network`.
- **Reproducibility:** pinned upstream commit, archive SHA256 verification,
  pnpm frozen lockfile, explicit limited build-script approval.
- **Idempotency:** redeployments replace containers cleanly and do not delete
  the data volume.
- **Observability:** container healthchecks, validate playbook checks, service
  catalog health metadata, log inspection for restart loops/errors.
- **Storage safety:** persistent state stays on `dtop202311`, the approved
  replaceable-disk host. This is transient/rebuildable data; no backup is
  required.
- **Resource control:** memory and PID limits appropriate for a process that
  can intentionally create hundreds of concurrent network connections.

## Current state

- No ProxyFarm/proxy-server service exists in infrahub.
- No DNS records exist for `proxyfarm.nl` or `proxyfarm-api.nl`.
- `vault_proxyfarm_api_key` does not yet exist; user vault handoff is required
  before live deployment.
- Research and frontend build probe are complete and committed.

## Known limitations / risks

- The service intentionally connects to arbitrary global IP addresses and
  ports. This can resemble scanning and may affect egress reputation.
- Upstream query-string API keys are weak if exposed publicly. Risk is reduced
  by tailnet-only HTTPS access, no public exposure, and log care, but the
  upstream design cannot be fully fixed without a larger fork.
- `/grab` can trigger high-concurrency validation. Reverse-proxy and container
  limits reduce but do not eliminate resource-exhaustion risk.
- The console backend exposes rescrape/recheck POST actions. Authelia is the
  primary control for these routes.
- GitHub archive SHA256 is pinned as observed on 2026-12-24; if GitHub changes
  archive generation, the build should fail closed rather than silently accept
  a different archive.

## Vault handoff

Required before live deployment, not before implementation:

- key: `vault_proxyfarm_api_key`
- generation command:
  `printf 'vault_proxyfarm_api_key: "%s"\n' "$(openssl rand -hex 32)"`
- vault file:
  `levonk/active/02-config/ansible/inventories/group_vars/infrahub-levonk-all.vault.yml`
- user edit command from repo root: `scripts/edit-vault.sh`

## Out of scope

- Rewriting upstream authentication to header-based auth.
- Public internet exposure.
- Backup of transient proxy data.
- Upstream test suite development.
- Long-term maintenance of a fork beyond the minimal deployment patch.

## Acceptance criteria

- `just` deploy recipe exists and passes Ansible syntax/check validation.
- Image builds reproducibly and is registered in the build pipeline.
- Three containers run healthy on `dtop202311` after deployment.
- `https://proxyfarm.nl.levonk.com` requires Authelia and serves the React
  console through valid Traefik TLS.
- `https://proxyfarm-api.nl.levonk.com/stats?key=...` returns valid JSON with
  the correct key and 403 without/with an incorrect key.
- `/api/check` returns a disabled/403 response on the console backend.
- No direct Docker host-port bindings exist for the three containers.
- No plaintext secrets appear in the parent repository or `shared/`.
- Both service catalogs regenerate successfully and include ProxyFarm.
