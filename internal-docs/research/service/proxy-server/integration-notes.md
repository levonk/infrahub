# proxy-server Infrahub Integration Notes

## Placement

Target: `dtop202311` (Windows Docker Desktop host) per user decision.

This is consistent with the owner storage rule: `dtop202311` is the approved
host with spinning, replaceable disks for high-churn/transient-path storage.
The proxy collector's raw cache and SQLite database churn make flash-backed
hosts inappropriate.

## Exposure

Tailnet only per user decision. The service must not publish ports directly
to LAN/public interfaces. Ingress should flow through the existing tailnet
service exposure pattern for `*.nl.levonk.com` services. Authentication must
not rely solely on the upstream query-string key.

## Naming

Proposed service slug: `proxy-server`

Proposed inventory/category naming:

- role: `proxy-proxy-server` is technically consistent but awkward; prefer a
  concise functional role name such as `proxy-proxyfarm` if the service catalog
  display name is `ProxyFarm`
- image: `localnet-proxy-proxy-server` or `localnet-proxy-proxyfarm`
- container names: distinct API, console, and scheduler containers if split
- vault keys: `vault_proxy_server_api_key` or `vault_proxyfarm_api_key`

Final naming should be selected in the PRD/task breakdown and applied
consistently. The implementation guide requires `infra_` variable names.

## Expected files

Shared parent repository:

- `shared/active/02-config/ansible/infrastructure/ports.yml`
- `shared/active/02-config/ansible/infrastructure/domains.yml`
- `shared/active/02-config/ansible/infrastructure/storage.yml`
- possibly `shared/active/02-config/ansible/infrastructure/networks.yml`
- `shared/active/02-config/ansible/infrastructure/services.yml`
- `shared/active/03-container/services/.../Dockerfile...`
- `scripts/build-and-push-images.sh`
- `shared/active/02-config/ansible/roles/<role>/`
- Traefik dynamic template/registration if routed through existing Traefik
- `shared/active/02-config/ansible/playbooks/deploy-<service>.yml`
- `shared/active/02-config/ansible/playbooks/validate-<service>.yml`
- `justfile` and possibly `devbox.json` script entries

Client submodule:

- client infrastructure overrides only where values differ
- vault entry via user handoff, never direct agent edit
- regenerated `levonk/SERVICES.md` gitlink flow through the submodule's own
  branch/PR cycle

Generated parent artifact:

- repo-root `SERVICES.md`

## Port candidates

The `nl`/dtop service range currently uses ports through at least 4539.
Ports 4540+ appear available in static configuration but must still be checked
against both infrastructure port files and live `docker ps` output before use.

Likely needs:

- API host/container port
- console host/container port

The scheduler does not need a network port.

## Analogous implementation references

- `roles/career-jobops/` and `deploy-jobops.yml` for an upstream/prebuilt API
  service on the Windows Docker host
- `roles/ai-treg/` for a complete container role pattern with assertions,
  volumes, image pull, healthcheck, and verification
- `roles/tools-postiz/` or `roles/ai-acrm/` for nl-region Traefik topology
- `deploy-sandbox-proxy.yml` and sandbox proxy group variables for egress
  isolation concepts

## Windows Docker constraints

Windows Docker Desktop is not a normal Linux Docker host. Prior infrastructure
notes indicate `community.docker` may fail locally on Windows because of Python
OS-module assumptions. Existing roles use localhost delegation or Docker CLI
patterns where required. The implementation must copy an existing working
`windows_docker_hosts` pattern rather than inventing a new one.

## Security architecture notes

- Manual `/api/check` must be disabled or constrained because it accepts
  arbitrary target host/ports.
- The collector will initiate arbitrary outbound connections by design. Do not
  co-locate it with sensitive services on an unrestricted trusted network.
- Container egress cannot be constrained by destination without breaking the
  service, so isolation, observability, rate/resource limits, and tailnet-only
  ingress are the practical controls.
