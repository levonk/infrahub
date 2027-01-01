# remote-kuku-relay

Deploys the **experimental** [KuKu Remote](https://github.com/kukuvm/kuku-remote)
private relay ([`kukuvm/kuku-relay`](https://github.com/kukuvm/kuku-relay), MIT,
pre-1.0) as a Docker container on the Windows Docker Desktop host
(`dtop202311`). Tailscale/LAN only — no public exposure, no Traefik, no
Cloudflare DNS.

## Pin policy

KuKu is pre-1.0 with frequent breaking changes; the image tag is pinned
deliberately, never `latest`. Policy: newest upstream release at least 7 days
old. Resolved 2026-12-25:

| Artifact | Pinned version | Published (UTC) |
|---|---|---|
| Relay image `ghcr.io/kukuvm/kuku-relay` | `v0.1.9.016` | 2026-12-18T17:43Z |
| Client artifacts `kukuvm/kuku-remote` | `v0.1.9.016` | 2026-12-18T17:05Z |

`v0.1.9.017`..`v0.1.9.042` existed at resolution time but were all younger
than 7 days. Record the resolved image digest in the story 04-001 learnings
after the first deployment pull.

## Architecture

- `community.docker` modules (`docker_network`, `docker_volume`,
  `docker_image`, `docker_container`) manage all container resources — no
  Docker Compose anywhere.
- Every Docker task uses `delegate_to: localhost` with
  `docker_host: ssh://ansible@<windows-tailnet-host>` and a credential-free
  `DOCKER_CONFIG` (`~/.docker-no-creds`) — the exact established Windows
  Docker Desktop endpoint pattern copied from `tools-croc-relay`,
  `tools-stirling-pdf`, and `vpn-nordvpn-windows`. The modules execute with
  the controller's Python (docker SDK ships in the devbox env); nothing runs
  with the Windows remote interpreter.
- Both TCP **and** UDP are published on the relay port (upstream uses the
  same port for relay traffic and KRP-UDP/STUN hole-punching).
- The named data volume mounts at `/data` — the verified upstream state
  path. The image pre-creates `/data` owned by the non-root `kuku` user and
  Docker named volumes inherit that ownership on first use.
- Healthcheck: upstream `GET /healthz` on the container relay port
  (`curl -fsS http://127.0.0.1:<port>/healthz`), mirroring the upstream
  Dockerfile healthcheck.
- `RELAY_AUTO_UPDATE=false`: private self-hosted mode never phones home;
  upgrades are deliberate re-pins through this role.

## Secrets

`KUKU_RELAY_KEY` is populated exclusively from `vault_kuku_relay_access_key`
(no default secret, asserted >= 32 chars). The container task is `no_log`.

### Vault handoff (required before any deployment)

Ask the user to add exactly this vault key:

- **Key**: `vault_kuku_relay_access_key`
- **Vault file**:
  `<infrahub-repo-root>/levonk/active/02-config/ansible/inventories/group_vars/infrahub-levonk-all.vault.yml`
- **Generator command** (prints the complete YAML line):

  ```bash
  printf 'vault_kuku_relay_access_key: "%s"\n' "$(openssl rand -hex 24)"
  ```

- **Edit command** from the infrahub repo root:

  ```bash
  scripts/edit-vault.sh
  ```

The user runs the edit command, generates the value with the generator
command, pastes the resulting YAML line, saves, and exits. Never print or
transcript the resulting value.

## Rollback

1. Stop/remove client configuration on endpoints first (see
   `remote-kuku-client` README).
2. Stop and remove the relay container:
   `docker rm -f <container-name>` through the same SSH Docker endpoint.
3. Remove the dedicated Docker network if no longer used.
4. **Preserve the named data volume by default** — it may hold relay
   identity/runtime state. Remove it only on explicit user instruction.
5. Do not rotate or delete the vault key automatically; that is an operator
   decision after endpoint cleanup.

## Known limitations

- Windows ARM64 has **no official client artifact** — documented, not
  silently ignored (irrelevant to the x86_64 relay host itself).
- KuKu is pre-1.0: review upstream release notes before every re-pin.
- `community.docker` over `ssh://` relies on the controller's docker SDK
  SSH transport and the operator's `~/.ssh/config` for the Windows host —
  the same endpoint the docker CLI pattern uses. First live run belongs to
  the user-approved orchestrator deployment.
