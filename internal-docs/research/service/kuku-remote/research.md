# Research: KuKu Remote (self-hosted remote desktop)

## Service Overview

**KuKu Remote** is a very young, pre-1.0 open-source remote desktop / remote
access system (current release line: `v0.1.9.041`). It follows the RustDesk
model: a lightweight self-hosted **relay** server plus native GUI **clients**
on the endpoints. Because it is pre-1.0, expect breaking changes between
releases; pin versions deliberately and treat this deployment as
**experimental**.

- **Relay source repo**: https://github.com/kukuvm/kuku-relay (MIT license)
- **Relay container image**: `ghcr.io/kukuvm/kuku-relay:latest`
- **Product/docs site**: https://github.com/kukuvm (project org)
- **Type**: Central relay service (container) + native clients on endpoints

## Verified image manifest facts (2026-12)

- `ghcr.io/kukuvm/kuku-relay:latest` publishes **both `linux/amd64` and
  `linux/arm64`** — the same image can run on x86_64 Windows Docker Desktop
  (dtop202311) and on ARM64 Linux/Apple-Silicon-adjacent hosts.
- `ghcr.io/ylianst/meshcentral:latest` likewise publishes **both `linux/amd64`
  and `linux/arm64`** (see the MeshCentral research doc).
- Apache Guacamole images are also multi-arch (`linux/amd64` + `linux/arm64`),
  but Guacamole is **comparison/research only and out of scope** — it is not
  deployed.

## Relay deployment artifacts

- Docker image: `ghcr.io/kukuvm/kuku-relay:latest` (multi-arch, above).
- Default listen port: **17690 TCP + UDP** (both protocols on the same port).
- Private/self-hosted mode requires the environment variable
  `KUKU_RELAY_KEY` — a shared secret, **minimum 8 characters**, that clients
  must present to use the relay. This is the primary access-control mechanism.
- Supported relay environment variables verified from the upstream Dockerfile
  and compose reference include:
  - `RELAY_MODE=self-hosted` — private self-hosted mode.
  - `KUKU_RELAY_KEY` — access key for private mode (vault-managed).
  - `RELAY_HOST` — bind address (`0.0.0.0` in container).
  - `RELAY_PORT` — container listen port.
  - `RELAY_PUBLIC_PORT` — externally published port advertised in generated
    relay import information when it differs from the container port.
  - `RELAY_TRUST_PROXY` — trust reverse-proxy forwarding headers (not needed
    for the planned direct Tailscale/LAN deployment).
  - `RELAY_PUBLIC_URL` — advertised public URL of the relay (not needed unless
    a reverse proxy/TLS endpoint is introduced).
- State: the relay is nearly stateless in private mode, but upstream mounts
  `/data` as its state volume (`kuku-relay-state:/data` in the reference
  deployment). Use the infrahub named volume at `/data`; do not invent another
  path. Treat it as stateful-lite.
- The image has an upstream HTTP health endpoint at `/healthz` and the
  Dockerfile healthcheck uses `http://127.0.0.1:${RELAY_PORT}/healthz`.

## Client deployment artifacts

- **Windows**: official **x64 MSI** installer exists. There is **no official
  Windows ARM64 artifact** — Windows-on-ARM endpoints cannot run KuKu natively
  today.
- **macOS**: clients exist for **both x64 and arm64** (Apple Silicon
  supported).
- **Linux**: clients include **aarch64** builds in addition to x86_64.
- **macOS TCC caveat**: screen recording / accessibility permissions are
  manual user grants (System Settings → Privacy & Security). This cannot be
  automated by Ansible — expect a one-time per-host human step, same as
  RustDesk.

## ARM compatibility summary

| Artifact | x86_64 | arm64 |
|---|---|---|
| Relay container (`ghcr.io/kukuvm/kuku-relay`) | yes | yes |
| Windows client | yes (MSI) | **no official artifact** |
| macOS client | yes | yes |
| Linux client | yes | yes (aarch64) |

Implication for the fleet: `dtop202311` (Windows x64) and `lzkmbp2018`
(Intel Mac) are fine experiment endpoints. `lzkmm2026` (Apple Silicon) can
run the macOS arm64 client, and the relay container could run on ARM64 if it
is ever moved off dtop202311.

## Ports

| Port | Proto | Purpose |
|---|---|---|
| 17690 | TCP+UDP | Relay listen port (client connections + relayed traffic) |

Infrahub allocation: `infra_port_remote_kuku_relay_host` /
`infra_port_remote_kuku_relay_container` = `"17690"` (shared schema; no
conflict found against shared or levonk `ports.yml`, and 18080/18443 are
already taken by other services).

## Secrets

- `vault_kuku_relay_access_key` (future vault key; do **not** create in this
  planning story) — maps to `KUKU_RELAY_KEY`. Generate with at least 32
  characters of entropy even though upstream only requires 8.

## Automation caveats

- **Windows Docker Desktop**: `community.docker` modules fail on Windows
  targets (`grp` is Unix-only). Container management on dtop202311 must use
  the established pattern: `delegate_to: localhost` with
  `DOCKER_HOST: ssh://<windows-wsl>` plus a credential-free `DOCKER_CONFIG`,
  and `ansible.windows.win_shell` for host-level tasks. See
  `shared/active/02-config/ansible/AGENTS.md` → "Windows Docker Desktop
  Gotchas".
- **Env values must be strings** in `community.docker.docker_container`
  (`KUKU_RELAY_KEY` must render as a string).
- **Pre-1.0 instability**: do not float on `latest`. Pin an explicit tag and
  record the resolved digest in learnings. At planning time `v0.1.9.014`
  (published 2026-12-17) was the newest release at least seven days old;
  `v0.1.9.041` was the newest observed release but was less than one day old.
  The implementation agent should reconfirm release recency and pin relay +
  client artifacts to the same deliberate version.
- **No public exposure**: the relay is experimental — Tailscale/LAN only, no
  Traefik/Cloudflare ingress. `RELAY_PUBLIC_URL` should reference the
  Tailscale hostname if set at all.
- **macOS clients**: TCC grants are manual (see above).
- **Key rotation**: because the relay key is the only access control,
  rotating it means reconfiguring every client; store it in the vault and
  template client config from the same vault reference.

## Sources

- https://github.com/kukuvm/kuku-relay — relay source repo (MIT), env vars,
  self-hosted mode, default port 17690.
- `ghcr.io/kukuvm/kuku-relay` — GHCR package manifests (multi-arch verified
  2026-12).
- KuKu release line observed: `v0.1.9.041` (pre-1.0); `v0.1.9.014` was the newest >=7-day-old release at planning time.
