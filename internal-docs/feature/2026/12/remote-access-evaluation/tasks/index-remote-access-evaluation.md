# Task Index: remote-access-evaluation

**PRD**: `internal-docs/feature/2026/12/remote-access-evaluation/prd.md`
**Research**: `internal-docs/research/service/kuku-remote/`, `internal-docs/research/service/meshcentral/`
**Implementation guide**: `.agents/workflows/infrahub-add-new-service.md`

## Stories

| ID | Title | Status | Depends | Branch |
|----|-------|--------|---------|--------|
| 01-001 | Planning + catalog: research docs, PRD, shared infra schema additions (ports/domains/storage/networks), services.yml entries, catalog regeneration. No roles/playbooks, no host mutation. | [x] Done | — | feature/current/execute-upsert/01-001-remote-access-planning |
| [02-001](tasks-remote-access-evaluation-02-001-kuku-relay-clients.md) | KuKu relay container deployment on dtop202311 + KuKu client deployment on dtop202311/lzkmbp2018. Roles, deploy playbook, vault handoff for `vault_kuku_relay_access_key`, macOS TCC handoff notes. | [ ] Todo | 01-001 | — |
| [03-001](tasks-remote-access-evaluation-03-001-meshcentral-server-agents.md) | MeshCentral server container on dtop202311 + agents on endpoints. Roles, deploy playbook, vault handoff for `vault_meshcentral_admin_username`/`vault_meshcentral_admin_password`, first-account + enrollment automation design, backup/restore plan for `meshcentral-data`. | [ ] Todo | 01-001 | — |
| [04-001](tasks-remote-access-evaluation-04-001-validation-learnings.md) | Validation/deployment/verification end-to-end + learnings documentation (resolved image digests, enrollment automation outcome, backup verification, TCC steps). | [ ] Todo | 02-001, 03-001 | — |

## Execution Order

**Batch 1**: 01-001 (this story) — documentation + shared/client infra schema
only. Deliberately excludes roles/playbooks so 02-001 and 03-001 can be
parallelized later: they touch disjoint role/playbook file sets
(`remote-kuku-*` vs `remote-meshcentral-*`). Both will need small additive
edits to `services.yml` if probe/health fields are refined — sequence those
edits or accept a trivial rebase.

**Batch 2 (parallel)**: 02-001, 03-001 — after 01-001 merges.

**Batch 3**: 04-001 — after both deployments exist.

## Deployment Notes (constraints discovered in research — binding on later stories)

- KuKu relay: port 17690 TCP+UDP (both), `KUKU_RELAY_KEY` env (min 8 chars —
  vault-generate 32+), supports `RELAY_TRUST_PROXY` / `RELAY_PUBLIC_URL`.
  Image `ghcr.io/kukuvm/kuku-relay` is multi-arch (amd64+arm64).
- KuKu clients: Windows x64 MSI only (no Windows ARM64 artifact), macOS
  x64+arm64, Linux incl. aarch64. macOS TCC permissions are manual.
- MeshCentral: `ghcr.io/ylianst/meshcentral` multi-arch (amd64+arm64+armv7).
  Server is Node.js; browser clientless UI. Agents for Windows/macOS/Linux.
- MeshCentral `meshcentral-data` loss orphans ALL agents — persistent named
  volumes + backup verification are mandatory deliverables of 03-001.
- MeshCentral in-app updater must NOT be used inside the container.
- Use host port 20843 (not 443) — dtop202311 already has web services.
- 18080/18443 are already assigned (coredns health container / osint sandbox)
  — do not use.
- Windows Docker Desktop: community.docker cannot run on Windows targets —
  use delegate_to: localhost + `DOCKER_HOST: ssh://` + credential-free
  DOCKER_CONFIG, win_shell for host tasks.
- All services experimental: Tailscale/LAN only, no public Traefik, no
  Cloudflare DNS records.
