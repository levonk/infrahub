---
story_id: "03-001"
story_title: "Create proxy-proxyfarm Ansible role for dtop202311"
story_name: "ansible-role"
prd_name: "proxy-server"
prd_file: "internal-docs/feature/todo/proxy-server/feat-20261224-proxy-server.md"
phase: 3
parallel_id: 2
branch: "feature/current/proxy-server/story-03-001-ansible-role"
status: "done"
dependencies: ["01-001", "02-001"]
parallel_safe: false
modules: ["ansible-role", "windows-docker", "containers"]
priority: "MUST"
risk_level: "high"
tags: ["ansible", "windows-docker", "proxyfarm"]
create-date: "2026-12-24"
update-date: "2026-12-24"
---

## Summary

Create `shared/active/02-config/ansible/roles/proxy-proxyfarm/` modeled on the
working Windows Docker deployment patterns (`career-jobops`, `tools-postiz`,
`ai-acrm` as applicable). The role deploys console, API, and scheduler
containers on `dtop202311`.

## Required implementation

- Follow root and Ansible AGENTS rules. Where Windows Docker requires the
  existing ssh-tunneled Docker CLI pattern, copy the established pattern rather
  than inventing a new one.
- Assert required variables and fail early if `vault_proxyfarm_api_key` is
  absent when deployment is attempted.
- Ensure dedicated `proxyfarm-network` and data volume exist.
- Pull the locally built `localnet-proxy-proxyfarm` image from the configured
  LAN registry; never build on the target.
- Deploy three containers from the same image:
  - console mode, container port 8901, no upstream app key;
  - API mode, container port 8899, with vaulted key passed securely;
  - scheduler mode, no ingress port.
- Do not publish direct host ports for any container.
- Attach all three to `proxyfarm-network`; attach only console and API to
  `traefik-windows-network` (either in role or through the existing Traefik
  role integration, matching precedent).
- Mount the shared data volume at `/app/data` in all three containers.
- Add healthchecks: console HTTP `/` or `/api/stats` as appropriate; API
  `/stats` with key without logging it; scheduler process/activity health using
  a practical available mechanism.
- Set memory/PID limits, restart policy, log limits, no-new-privileges, and
  non-root operation consistent with the image.
- Use `no_log` for key-bearing tasks/output.
- Provide handlers, meta, README, and idempotent cleanup/redeploy behavior.
- Do not edit vault or store plaintext secrets.

## Definition of Done

- Role files are complete and follow repository naming/lint conventions.
- All infra values resolve through `infra_*` variables and secrets through
  `vault_proxyfarm_api_key`.
- No host ports are published.
- Console/API/scheduler topology matches the PRD.
- Role passes Ansible syntax validation once wired and static lint validation.
