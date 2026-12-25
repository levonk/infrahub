---
story_id: "02-001"
story_title: "KuKu relay container on dtop202311 plus KuKu clients on experiment endpoints"
story_name: "kuku-relay-clients"
prd_name: "remote-access-evaluation"
prd_file: "internal-docs/feature/2026/12/remote-access-evaluation/prd.md"
phase: 2
parallel_id: 2
branch: "feature/current/execute-upsert/02-001-kuku-relay-clients"
status: "todo"
assignee: ""
reviewer: ""
dependencies: ["01-001"]
parallel_safe: true
modules: ["ansible-role", "windows-docker-delegate", "macos-client", "vault-handoff"]
priority: "MUST"
risk_level: "medium"
tags: ["remote-access", "kuku", "experimental", "windows-docker", "macos", "vault"]
due: "2026-12-24"
created_at: "2026-12-24"
updated_at: "2026-12-24"
---

## Summary

Deploy the experimental KuKu Remote private relay as a Docker container on
`dtop202311` and install/configure KuKu clients on the two x86_64 experiment
endpoints: `dtop202311` (Windows) and `lzkmbp2018` (Intel macOS). The relay is
Tailscale/LAN-only, keyed by vault-managed `vault_kuku_relay_access_key`, uses
only the infrastructure variables allocated in story 01-001, and is managed
through the established Windows Docker Desktop delegate/SSH pattern.

## Current State

- Story 01-001 allocates:
  - `infra_port_remote_kuku_relay_host` / `infra_port_remote_kuku_relay_container` = 17690
  - `infra_hostname_remote_kuku_relay` = `localnet-remote-kuku-relay`
  - `infra_storage_remote_kuku_relay_data_volume` = `localnet-remote-kuku-relay-data-volume`
  - `infra_network_remote_kuku_network_name` = `remote-kuku-network`
- Research facts:
  - Image: `ghcr.io/kukuvm/kuku-relay` (multi-arch `linux/amd64` + `linux/arm64`; host is x86_64)
  - Relay listens on the same port for TCP and UDP
  - Private mode requires `KUKU_RELAY_KEY`; upstream minimum is 8 chars, but we require 32+ chars of generated entropy
  - Optional env vars include `RELAY_TRUST_PROXY` and `RELAY_PUBLIC_URL`
  - KuKu is pre-1.0 (`v0.1.9.041` observed) and must be treated as experimental
  - Windows x64 client exists; **no official Windows ARM64 artifact**
  - macOS x64/arm64 clients exist; macOS TCC grants are manual
- No KuKu role, playbook, vault key, or client configuration exists yet.

## Scope

In scope:

- `shared/active/02-config/ansible/roles/remote-kuku-relay/`
- `shared/active/02-config/ansible/roles/remote-kuku-client/` if client logic is substantial enough to separate; otherwise a clearly separated client include in the relay feature role is acceptable only if consistent with repo role decomposition conventions
- `shared/active/02-config/ansible/playbooks/deploy-kuku-relay.yml`
- `shared/active/02-config/ansible/playbooks/deploy-kuku-client.yml` (or one orchestrating playbook with explicit tags if repo convention favors that)
- Windows Docker Desktop container lifecycle through `delegate_to: localhost` + `DOCKER_HOST: ssh://...` + credential-free `DOCKER_CONFIG`
- Manual vault handoff instructions for `vault_kuku_relay_access_key`
- Manual macOS TCC handoff instructions for `lzkmbp2018`
- Syntax/check-mode validation only. Live host mutation is user-approved orchestrator work, not silently executed by the coding agent.

Out of scope:

- MeshCentral (story 03-001)
- End-to-end validation/learnings consolidation (story 04-001)
- Public Traefik exposure, Cloudflare DNS records, or internet ingress
- Docker Compose in any form
- `community.docker` execution directly on the Windows target
- Mutation of `lzkmm2026`, OCI, RustDesk, Sunshine/Moonlight, or any non-experiment host

## Sub-Tasks

- [ ] Before implementation, refresh the `levonk` submodule and confirm the vault file is canonical and clean enough for a user edit. Do not overwrite divergent or uncommitted vault changes; stop and report if they exist.
- [ ] Produce the vault handoff below and wait for user confirmation before any deployment requiring the key.
- [ ] Create `roles/remote-kuku-relay/` with `defaults/main.yml`, `meta/main.yml`, `tasks/main.yml`, `handlers/main.yml`, `templates/` as needed, and `README.md`.
- [ ] Role defaults must reference infra variables only:
  - `remote_kuku_relay_image: "ghcr.io/kukuvm/kuku-relay"`
  - `remote_kuku_relay_image_tag` pinned deliberately for the experiment (never `latest`; `v0.1.9.014` was the newest >=7-day-old release at planning time, but reconfirm before implementation); document the resolved tag/digest for story 04-001
  - `remote_kuku_relay_container_name: "{{ infra_hostname_remote_kuku_relay }}"`
  - `remote_kuku_relay_network_name: "{{ infra_network_remote_kuku_network_name }}"`
  - `remote_kuku_relay_data_volume: "{{ infra_storage_remote_kuku_relay_data_volume }}"`
  - `remote_kuku_relay_port_host: "{{ infra_port_remote_kuku_relay_host }}"`
  - `remote_kuku_relay_port_container: "{{ infra_port_remote_kuku_relay_container }}"`
  - `remote_kuku_relay_access_key: "{{ vault_kuku_relay_access_key }}"` with no default secret
- [ ] Container tasks must use `community.docker.docker_network`, `docker_volume`, `docker_image`, and `docker_container`; never shell Docker Compose.
- [ ] For Windows Docker Desktop, execute Docker modules with `delegate_to: localhost`, `DOCKER_HOST: ssh://<established-windows-docker-endpoint>`, and the repo's credential-free temporary `DOCKER_CONFIG` pattern. Copy the exact pattern from an existing Windows Docker role/playbook rather than inventing a variant.
- [ ] Publish both TCP and UDP on the relay port using `published_ports` entries rendered from infra vars. Do not hardcode `17690` in the role.
- [ ] Mount the named data volume at `/data` (verified upstream state path).
- [ ] Set these env values as strings: `RELAY_MODE: "self-hosted"`, `RELAY_HOST: "0.0.0.0"`, `RELAY_PORT` from the container port variable, `RELAY_PUBLIC_PORT` from the host port variable, and `KUKU_RELAY_KEY` from the vault. Set `RELAY_PUBLIC_URL` only if needed, using the Tailscale/LAN hostname rather than a public domain. Do not enable proxy trust unless a tested reverse proxy exists; none is planned.
- [ ] Configure the container healthcheck against the verified upstream `GET /healthz` endpoint on the container relay port.
- [ ] Use `restart_policy: unless-stopped`, explicit image pull/recreate behavior, `no-new-privileges` where supported, and no host network mode.
- [ ] Create deploy playbook(s) targeting `windows_docker_hosts` with `--limit dtop202311` for relay deployment.
- [ ] Implement endpoint client installation:
  - Windows x64 `dtop202311`: download/install the official MSI using Ansible Windows modules/win_shell as appropriate; verify installed binary/service.
  - macOS x64 `lzkmbp2018`: install the official macOS client artifact/package using the repo's macOS conventions; configure it for the private relay.
  - Client configuration must use the same vault key reference and relay endpoint rendered from infra variables/Tailscale host information. Do not write plaintext secrets to repo files or logs.
- [ ] Clearly separate what can be automated from what cannot. macOS Screen Recording/Accessibility TCC grants are manual and must not be falsely marked complete.
- [ ] Add or update playbook-to-inventory documentation in `shared/active/02-config/ansible/AGENTS.md` only if repo convention requires new playbooks to be listed there.
- [ ] Run syntax and lint validation listed below. Do not run live deployment unless separately authorized by the user/orchestrator.

## Manual Vault Handoff (required before deployment)

Ask the user to add exactly this vault key after confirming canonical vault lineage:

- Key: `vault_kuku_relay_access_key`
- Vault file: `<infrahub-repo-root>/levonk/active/02-config/ansible/inventories/group_vars/infrahub-levonk-all.vault.yml`
- Copyable generator command (prints the complete YAML line):

```bash
printf 'vault_kuku_relay_access_key: "%s"\n' "$(openssl rand -hex 24)"
```

- Copyable edit command from the infrahub repo root:

```bash
scripts/edit-vault.sh
```

Tell the user: run the edit command, generate the value with the generator command, paste the resulting YAML line, save, and exit. Never print or transcript the resulting value.

## Manual macOS TCC Handoff (required after client install)

On `lzkmbp2018`, the user must manually grant KuKu the permissions macOS requests for remote control/screen sharing, typically:

1. System Settings → Privacy & Security → Screen Recording → enable KuKu.
2. System Settings → Privacy & Security → Accessibility → enable KuKu.
3. Restart the KuKu client if macOS prompts or if screen capture/input control does not work.

These are per-user/per-host TCC grants and cannot be completed or truthfully verified as granted by Ansible.

## Acceptance Criteria

- Given the relay role, when its tasks are inspected, then every port, hostname, network, and volume reference resolves through an `infra_*` variable and no literal `17690` appears in role/playbook/templates.
- Given the relay container definition, when rendered, then it publishes both TCP and UDP on the configured relay port and uses the configured dedicated network and named data volume.
- Given the Windows target, when container tasks run, then all Docker modules execute through the established localhost delegate/SSH Docker endpoint pattern; no `community.docker` task executes directly with a Windows remote interpreter.
- Given secrets handling, when the repository is searched, then `KUKU_RELAY_KEY` is populated only from `vault_kuku_relay_access_key`; no plaintext key or generated value exists in `shared/`, logs, docs, or client inventory.
- Given the KuKu client installation design, when applied to x64 endpoints, then `dtop202311` and `lzkmbp2018` are configured for the private relay and the Windows ARM64 limitation is documented rather than silently ignored.
- Given macOS, when deployment completes, then the output/handoff explicitly says TCC permission granting remains manual.
- Given validation, when `ansible-playbook --syntax-check` and targeted `ansible-lint` run, then they pass with no new violations.
- Given check mode, when the deploy playbook is run in `--check` where supported, then failures caused by missing vault keys are expected pre-handoff but no undefined infra variables or syntax errors remain.

## Test Plan

Static/offline validation:

```bash
source scripts/ensure-env.sh
just ansible-lint
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/deploy-kuku-relay.yml \
  --syntax-check --vault-password-file ~/.ansible/vault_password
```

Targeted dry-run validation after the vault handoff and with explicit user approval for host access:

```bash
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/deploy-kuku-relay.yml \
  --limit dtop202311 --check --diff --vault-password-file ~/.ansible/vault_password
```

Post-deployment smoke checks belong to the deployment/orchestrator step and must verify:

- Container exists and is running under the configured container name.
- TCP and UDP listeners are bound on the configured port.
- Windows and macOS clients can reach the relay over Tailscale/LAN.
- A controlled client-to-client session works after macOS TCC grants.

## Observability

- Role should expose enough Ansible debug output to identify container state, image tag/digest, published protocols, and endpoint configuration without printing secret values.
- Add no metrics endpoint unless upstream exposes one; update `services.yml` monitoring fields only if verified.
- Document absence of a health endpoint rather than inventing an invalid HTTP probe.

## Compliance

- No Docker Compose.
- No public Traefik exposure or Cloudflare DNS records.
- No hardcoded ports, IPs, hostnames, volume names, or network names outside infrastructure schema variables.
- No secrets in `shared/` or plaintext files.
- Windows Docker Desktop must use the delegate/SSH pattern.
- KuKu is experimental/pre-1.0; pin deliberately and record resolved image digest for story 04-001.
- Do not claim Windows ARM64 support.

## Risks & Mitigations

- **Pre-1.0 breaking changes**: pin image tag/digest and record the exact artifact in learnings.
- **Relay key rotation pain**: centralize key reference so future rotation touches one vault value plus redeployment.
- **Wrong Windows Docker pattern**: copy the established working delegate/SSH pattern exactly; do not improvise direct Docker modules on Windows.
- **TCC false positive**: treat macOS permission grant as manual acceptance evidence, not an automated fact.
- **Unknown upstream state path**: verify image filesystem/docs before finalizing the volume mount; stop if upstream documentation conflicts with research.

## Dependencies & Sequencing

- **Dependencies**: 01-001 planning/catalog/schema allocations.
- **Dependants**: 04-001 end-to-end validation and learnings.
- **Parallel-safe**: true with 03-001 because roles/playbooks are disjoint; any edits to shared catalog docs must be small and additive.

## Rollback

Rollback must be documented in the role/playbook or runbook and must support:

1. Stop and remove the KuKu client configuration/service on endpoints.
2. Uninstall the client package where the platform installer supports clean uninstall.
3. Stop/remove the relay container.
4. Remove the dedicated Docker network if no longer used.
5. Preserve the named data volume by default for investigation; remove it only by explicit user instruction because it may contain relay identity/runtime state.
6. Do not rotate or delete the vault key automatically; document it as an operator decision after endpoint cleanup.

## Definition of Done

- Roles/playbooks are implemented, statically validated, and ready for user-approved deployment.
- Vault and TCC handoffs are exact, copyable, and acknowledge manual steps.
- No host mutation has occurred without explicit approval.
- Story index status is updated by the executing controller.

## STOP Conditions

- Vault lineage is divergent or dirty in a way that cannot be safely refreshed.
- User does not confirm the vault key handoff before deployment.
- Upstream artifacts/documentation contradict the researched port, env var, image, or client platform assumptions.
- The established Windows Docker delegate/SSH pattern cannot be reused.
- Any requirement would force public exposure, Docker Compose, direct Windows Docker modules, or plaintext secrets.

## Maintenance Notes

- KuKu is pre-1.0; review upstream release notes before every image/client update.
- Reassess Windows ARM64 support when upstream publishes an artifact.
- Do not move this service onto `lzkmm2026` or other non-replaceable flash storage; transient/high-churn service hosting remains governed by owner storage rules.

## Commit Conventions

- Commit subject: `feat(remote-access): add KuKu relay and client deployment automation`
- Body: summarize role/playbook files, validation commands, manual handoffs, and any deliberately unrun host mutations.

## Changelog

- 2026-12-24: Story created from remote-access-evaluation PRD.
