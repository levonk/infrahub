# proxy-proxyfarm

Deploys **ProxyFarm** — the locally built, pinned, hardened packaging of
[`samiahraf/proxy-server`](https://github.com/samiahraf/proxy-server) — on
`dtop202311` (Windows Docker Desktop, nl region).

## Topology

Three containers from one image (`<lan-registry>/localnet-proxy-proxyfarm`,
pulled from the LAN registry — never built on the target):

| Container | Mode | Container port | Ingress |
|---|---|---|---|
| `localnet-proxyfarm-console` | `console` | 8901 | Traefik → `proxyfarm.nl.<base>` (Authelia-gated) |
| `localnet-proxyfarm-api` | `api` | 8899 | Traefik → `proxyfarm-api.nl.<base>` (upstream key, no SSO) |
| `localnet-proxyfarm-scheduler` | `scheduler` | — | none |

- **No host ports are published** for any container. Traefik reaches the
  console and API over `traefik-windows-network`; inter-container traffic uses
  the dedicated `proxyfarm-network` bridge. The scheduler never joins the
  Traefik network.
- All three containers mount one shared volume
  (`localnet-proxyfarm-data-volume`) at `/app/data` (shared SQLite + scrape
  state). The role never deletes this volume.
- Every container: `unless-stopped` restart policy, memory + PID limits,
  json-file log rotation, `no-new-privileges`, non-root (in-image `proxyfarm`
  user), and a mode-appropriate healthcheck.

## Why the ssh-tunneled Docker CLI pattern

`community.docker` modules cannot run on Windows targets (Ansible core
`basic.py` imports `grp`, Unix-only) and cannot use the system SSH client for
`delegate_to: localhost` (paramiko key-discovery failure). This role copies
the established `ai-acrm` / `search-hister` pattern: `ansible.builtin.shell` /
`command` with `DOCKER_HOST: ssh://` and `delegate_to: localhost`. This is the
sanctioned Windows-Docker exception to the "community.docker modules only"
rule — the rule exists to ban `docker compose` and unmanaged mutation, both of
which this pattern still avoids.

## Healthchecks

The runtime image is `python:3.12-slim` — it ships neither `curl` nor `wget`,
so all probes are `python -c` one-liners:

- **console**: HTTP GET `/` via `urllib` — 200 (or followed redirect) is
  healthy.
- **api**: `urllib` probe of `/stats` **without** the key. The keyed upstream
  answers 401/403; the probe treats any `HTTPError` as healthy (the HTTP layer
  answered) and only a connection failure as unhealthy. The key is
  deliberately absent — baking it into `--health-cmd` would expose it in
  `docker inspect` output.
- **scheduler**: process liveness via `/proc` — the entrypoint loop always has
  a live child (the python pass or the sleep it waits on). There is no HTTP
  endpoint to probe; if the loop dies the container exits nonzero and the
  restart policy handles recovery.

## Secret handling

`PROXYFARM_API_KEY` is forwarded to the API container as a **bare**
`-e PROXYFARM_API_KEY` reference: the docker CLI copies the value from its own
process environment (supplied through the task `environment:`), so the secret
never appears in the shell command string. The deploy task is `no_log: true`.
An empty key leaves the machine API open (upstream treats unset as no-auth),
so the role asserts `vault_proxyfarm_api_key` is non-empty before deploying.

### Vault handoff (required before live deployment)

- key: `vault_proxyfarm_api_key`
- generation command:
  `printf 'vault_proxyfarm_api_key: "%s"\n' "$(openssl rand -hex 32)"`
- vault file:
  `levonk/active/02-config/ansible/inventories/group_vars/infrahub-levonk-all.vault.yml`
- edit command from repo root: `scripts/edit-vault.sh`

## Volume ownership

Windows Docker Desktop volumes are root-owned by default (no `userns-remap`),
and the image's `proxyfarm` user UID is assigned dynamically at build time.
The role runs the proxyfarm image itself once with `--user root` and an
entrypoint override to `chown -R proxyfarm:proxyfarm /data` by **name** —
correct for whatever UID the pinned build assigned, with no hardcoded UID.

## Variables

See `defaults/main.yml`. All hostnames, ports, networks, storage names, and
the registry resolve through `infra_*` infrastructure variables; the only
secret is `vault_proxyfarm_api_key`. The `*_host` port variables in
`ports.yml` are reserved allocations only — they are intentionally never
published.

## Out of scope here

- Traefik dynamic config + DNS records: story 04-001
  (`proxy_traefik_windows` templates).
- Deploy/validate playbooks and just recipes: story 05-001.
- Image build/push: story 01-001 (`scripts/build-and-push-images.sh`).
