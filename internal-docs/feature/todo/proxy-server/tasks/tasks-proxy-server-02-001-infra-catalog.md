---
story_id: "02-001"
story_title: "Add ProxyFarm infrastructure variables, catalog metadata, and regenerate service catalogs"
story_name: "infra-catalog"
prd_name: "proxy-server"
prd_file: "internal-docs/feature/todo/proxy-server/feat-20261224-proxy-server.md"
phase: 2
parallel_id: 1
branch: "feature/current/proxy-server/story-02-001-infra-catalog"
status: "todo"
dependencies: []
parallel_safe: true
modules: ["ansible-infrastructure", "service-catalog", "yaml"]
priority: "MUST"
risk_level: "medium"
tags: ["infra-vars", "services-catalog", "proxyfarm"]
create-date: "2026-12-24"
update-date: "2026-12-24"
---

## Summary

Add shared infrastructure schema entries and service catalog metadata for
ProxyFarm, then regenerate the repo-root and levonk service catalogs as required
by the implementation guide.

## Required implementation

- Add ports to `shared/active/02-config/ansible/infrastructure/ports.yml`:
  - console host/container allocation, using nl range after 4539 unless a
    conflict is discovered;
  - API host/container allocation, next nl range value;
  - verify no conflicts in shared and levonk port files before choosing.
- Add hostnames/domains to `domains.yml`:
  - `proxyfarm.nl.{{ infra_domain_base }}`
  - `proxyfarm-api.nl.{{ infra_domain_base }}`
  - `localnet-proxyfarm-console`, `localnet-proxyfarm-api`,
    `localnet-proxyfarm-scheduler`
- Add `proxyfarm-network` to `networks.yml` unless an existing network is
  clearly correct. Do not use Traefik network for scheduler/database traffic.
- Add a persistent data volume to `storage.yml`.
- Add service metadata under `services:` in `services.yml` with accurate
  category, machine `dtop202311`, source repo, domains, ports, Traefik flag,
  network, health endpoint, and pipeline/alert fields consistent with nearby
  entries.
- Add/update service chain metadata only if a real existing chain applies; do
  not force it into an unrelated chain.
- Regenerate both catalogs with the documented just recipes. If generation of
  the client catalog requires submodule write access, make only the appropriate
  generated-file change inside the submodule and report it separately; do not
  commit inside the submodule.
- Do not add secrets or client-private values to shared files.

## Definition of Done

- All new values use `infra_` naming conventions.
- Chosen ports are conflict-checked and documented in comments.
- `services.yml` validates/generates without missing `source_repo` warnings
  for ProxyFarm.
- Repo-root `SERVICES.md` is regenerated.
- Client catalog state is explicitly reported if the submodule generated file
  changes.
