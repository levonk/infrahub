---
slug: remote-access-evaluation
title: Remote Access Evaluation — KuKu Remote + MeshCentral experimental central services (RustDesk remains baseline)
client: levonk
status: planning
created: 2026-12-24
tech-context: |
  ## Tech Context (Binding Constraint)
  - Config management: Ansible (roles under shared/active/02-config/ansible/roles/, playbooks under .../playbooks/)
  - Central services target: dtop202311 (Windows Docker Desktop, x86_64) — windows_docker_hosts inventory group
  - Windows Docker constraint: community.docker modules CANNOT run on Windows targets (grp is Unix-only). Use the established ssh-tunneled Docker CLI / delegate_to: localhost pattern with DOCKER_HOST: ssh:// and credential-free DOCKER_CONFIG; ansible.windows.win_shell for host-level tasks.
  - Experiment endpoints: dtop202311 (Windows x64) and lzkmbp2018 (Intel x86_64 Mac). ARM compatibility must be documented because lzkmm2026 is Apple Silicon/arm64.
  - Test runner: ansible-playbook --syntax-check, --check mode; validate-*.yml playbooks; ansible-lint
  - Package env: devbox + just (devbox env has known fragility — see sunshine-moonlight PRD notes; fall back to `nix shell nixpkgs#ansible -c` if broken)
  - Inventory: levonk/active/02-config/ansible/inventories/{windows-docker.yml,macos-hosts.yml}
  - Vault: ~/.ansible/vault_password + scripts/edit-vault.sh handoff — agent NEVER edits the vault
  Never use: docker compose, hardcoded IPs/ports (infra_* vars only), community.docker on Windows targets, plaintext secrets, public Traefik exposure for these experimental services
---

# PRD: Remote Access Evaluation — KuKu Remote + MeshCentral

## Goal

Stand up two **experimental** self-hosted remote access central services on
`dtop202311` (Windows Docker Desktop x86_64) so the fleet can evaluate
alternatives/complements to the RustDesk baseline:

1. **KuKu Remote relay** (`ghcr.io/kukuvm/kuku-relay`, MIT,
   https://github.com/kukuvm/kuku-relay) — private self-hosted relay keyed
   by `KUKU_RELAY_KEY`, plus KuKu clients on the experiment endpoints
   (`dtop202311`, `lzkmbp2018`).
2. **MeshCentral server** (`ghcr.io/ylianst/meshcentral`,
   https://github.com/Ylianst/MeshCentral) — clientless web UI + agents on
   the experiment endpoints, with durable `meshcentral-data`/`-files`/
   `-backups` volumes and vault-managed first-admin credentials.

Both central services are **Tailscale/LAN experimental only** — no public
Traefik exposure, no Cloudflare DNS records.

## Decision Record (scope locked by user, 2026-12-24)

- **RustDesk remains the normal baseline** — already deployed, unchanged.
- **Sunshine/Moonlight is already deployed** and is NOT part of this
  implementation.
- **Guacamole is comparison/research only** and is NOT deployed.
- **KuKu central + MeshCentral central run on dtop202311** as Docker
  containers (both images verified multi-arch `linux/amd64`+`linux/arm64`,
  so the x86_64 host is fine and future ARM migration is unblocked).
- **Experiment endpoints**: `dtop202311` (Windows x64) and `lzkmbp2018`
  (Intel x86_64 Mac). KuKu has no official Windows ARM64 client artifact;
  ARM notes are documented in research because `lzkmm2026` is Apple Silicon.
- **Ports**: KuKu relay 17690 TCP+UDP (host+container), MeshCentral
  HTTPS/agent 20843 (host+container). 18080/18443 are already assigned to
  other services and must not be used.
- **Maturity warning**: KuKu is pre-1.0 (`v0.1.9.041`) — treat as
  experimental, pin versions in implementation, expect breaking changes.

## Architecture

```
                 Tailscale / LAN only (no public ingress)
 ┌────────────────────────────────────────────────────────────┐
 │ dtop202311 (windows_docker_hosts — Windows Docker Desktop) │
 │                                                            │
 │  ┌──────────────────────┐   ┌───────────────────────────┐  │
 │  │ kuku-relay container │   │ meshcentral container     │  │
 │  │ 17690 TCP+UDP        │   │ 20843 TCP (HTTPS+agents)  │  │
 │  │ KUKU_RELAY_KEY env   │   │ volumes:                  │  │
 │  │ (vault-managed)      │   │  meshcentral-data/-files/ │  │
 │  └──────────┬───────────┘   │  -backups (named volumes) │  │
 │             │               └─────────────┬─────────────┘  │
 │  KuKu client (native)                     │                │
 └─────────────┼─────────────────────────────┼────────────────┘
               │                             │
        ┌──────┴───────┐              ┌──────┴───────────────┐
        │ lzkmbp2018   │              │ lzkmbp2018           │
        │ KuKu client  │              │ MeshCentral agent    │
        │ (macOS x64)  │              │ (macOS x64)          │
        └──────────────┘              └──────────────────────┘
        dtop202311 also runs KuKu client + MeshCentral agent (Windows x64)
        RustDesk baseline (hbbs/hbbr on OCI) — unchanged, not shown
```

## Stories

| ID | Title | Depends |
|----|-------|---------|
| 01-001 | Planning + catalog: research docs, PRD, infra schema (ports/domains/storage/networks), services.yml entries, catalog regeneration (THIS story — no roles/playbooks) | — |
| 02-001 | KuKu relay container deployment on dtop202311 + KuKu client deployment on dtop202311/lzkmbp2018 (roles, playbooks, vault handoff for `vault_kuku_relay_access_key`) | 01-001 |
| 03-001 | MeshCentral server container on dtop202311 + agent deployment on endpoints (roles, playbooks, vault handoff for `vault_meshcentral_admin_username`/`vault_meshcentral_admin_password`, backup verification design) | 01-001 |
| 04-001 | Validation/deployment/verification end-to-end + documentation of learnings (incl. resolved image digests, macOS TCC steps, enrollment automation outcomes) | 02-001, 03-001 |

## Acceptance Gates (feature level)

- All ports/volumes/networks referenced via `infra_*` vars — zero hardcoded
  ports/IPs anywhere in roles, templates, or playbooks.
- No secrets in `shared/` or plaintext anywhere; relay key and MeshCentral
  admin creds only via vault references with `scripts/edit-vault.sh` handoff.
- `community.docker` used for container lifecycle; NEVER `docker compose`;
  Windows-targeted container tasks use the ssh-tunneled delegate pattern.
- KuKu relay listens on 17690 TCP+UDP; MeshCentral answers HTTPS on 20843
  over Tailscale; agents enrolled and visible in the MeshCentral web UI.
- `meshcentral-data` persistence verified: container recreate does not
  orphan agents; backup/restore path documented.
- MeshCentral container in-app updater NOT used — updates only via image
  pull/recreate.
- SERVICES.md regenerated for both shared and levonk catalogs.
- ARM compatibility documented (done in research docs this story).

## Host Mutation Boundaries

- This story (01-001): **no host mutation at all** — planning, schema, and
  catalog artifacts only. No roles, no playbooks, no deployments, no vault
  edits.
- Later stories: mutation is limited to `dtop202311` (containers + native
  KuKu client + MeshCentral agent) and `lzkmbp2018` (KuKu client +
  MeshCentral agent). No mutation of `lzkmm2026`, OCI, or any other host.
  RustDesk, Sunshine/Moonlight deployments are untouched.

## File Map

| Area | Path | Story |
|------|------|-------|
| Research: KuKu | `internal-docs/research/service/kuku-remote/research.md` | 01-001 |
| Research: MeshCentral | `internal-docs/research/service/meshcentral/research.md` | 01-001 |
| PRD + task index | `internal-docs/feature/2026/12/remote-access-evaluation/{prd.md,tasks/index-remote-access-evaluation.md}` | 01-001 |
| Shared ports | `shared/active/02-config/ansible/infrastructure/ports.yml` (`infra_port_remote_kuku_relay_*`, `infra_port_remote_meshcentral_https_*`) | 01-001 |
| Shared hostnames | `shared/active/02-config/ansible/infrastructure/domains.yml` (`infra_hostname_remote_kuku_relay`, `infra_hostname_remote_meshcentral`) | 01-001 |
| Shared storage | `shared/active/02-config/ansible/infrastructure/storage.yml` (`infra_storage_remote_kuku_relay_data_volume`, `infra_storage_remote_meshcentral_{data,files,backups}_volume`) | 01-001 |
| Shared networks | `shared/active/02-config/ansible/infrastructure/networks.yml` (`infra_network_remote_kuku_network_name`, `infra_network_remote_meshcentral_network_name`) | 01-001 |
| Service catalog | `shared/active/02-config/ansible/infrastructure/services.yml` (2 entries: one KuKu relay, one MeshCentral server) | 01-001 |
| Client overrides | `levonk/active/02-config/ansible/infrastructure/` — only if client values differ from shared defaults (none anticipated; ports are non-conflicting as allocated) | 01-001 |
| Catalog regeneration | `SERVICES.md` (repo root) + `levonk/SERVICES.md` | 01-001 |
| KuKu roles/playbooks | `roles/remote-kuku-*`, `playbooks/deploy-kuku-*.yml` (later) | 02-001 |
| MeshCentral roles/playbooks | `roles/remote-meshcentral-*`, `playbooks/deploy-meshcentral-*.yml` (later) | 03-001 |
| Validation playbooks | `playbooks/validate-{kuku,meshcentral}.yml` (later) | 04-001 |

## Secrets / Vault Handoff Requirements (future stories)

Do NOT create these keys in this story. When implementation stories need
them, the agent handoff must include the exact key name, a fully copyable
generation command, the vault path
(`levonk/active/02-config/ansible/inventories/group_vars/infrahub-levonk-all.vault.yml`),
the containerized edit command (`scripts/edit-vault.sh`), and confirmation
the vault lineage was refreshed first.

- `vault_kuku_relay_access_key` — KuKu `KUKU_RELAY_KEY` (upstream minimum 8
  chars; generate 32+ for real entropy).
- `vault_meshcentral_admin_username` — MeshCentral first admin account.
- `vault_meshcentral_admin_password` — MeshCentral first admin password.

## Non-Goals (explicit)

- No RustDesk changes — it is the baseline and stays as-is.
- No Sunshine/Moonlight work — already deployed, out of scope.
- No Guacamole deployment — comparison/research only.
- No public Traefik exposure, no Cloudflare DNS records — Tailscale/LAN only.
- No use of the MeshCentral in-app updater.
- No `docker compose` anywhere; no community.docker directly on Windows.
- No Windows ARM64 client support claims — KuKu has no official artifact.
- No mutation of any host in this planning story; no roles/playbooks in
  this story.
