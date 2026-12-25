---
story_id: "05-001"
story_title: "Add ProxyFarm deploy/validate playbooks and just recipes"
story_name: "playbooks-recipes"
prd_name: "proxy-server"
prd_file: "internal-docs/feature/todo/proxy-server/feat-20261224-proxy-server.md"
phase: 5
parallel_id: 2
branch: "feature/current/proxy-server/story-05-001-playbooks-recipes"
status: "todo"
dependencies: ["03-001", "04-001"]
parallel_safe: false
modules: ["ansible-playbook", "just", "validation"]
priority: "MUST"
risk_level: "medium"
tags: ["ansible", "playbook", "validation", "just"]
create-date: "2026-12-24"
update-date: "2026-12-24"
---

## Summary

Create deployment and validation entrypoints for ProxyFarm and expose them
through the repository's just/devbox command surface.

## Required implementation

- Create `shared/active/02-config/ansible/playbooks/deploy-proxyfarm.yml`:
  - optional DNS phase or documented DNS dependency, matching current precedent;
  - role deployment against `windows_docker_hosts` / `dtop202311`;
  - Windows Traefik convergence phase.
- Create `shared/active/02-config/ansible/playbooks/validate-proxyfarm.yml`:
  - read-only checks for container existence/health/restart counts;
  - no direct host-port bindings;
  - console/API network attachment;
  - data volume attachment;
  - HTTP response checks that do not print secrets;
  - recent log scan for restart loops or concerning repeated errors.
- Add just recipes consistent with existing service deploy/validate naming and
  devbox script wiring where required.
- Use the correct inventory (`levonk/active/02-config/ansible/inventories/windows-docker.yml`)
  and vault password file pattern.
- Do not deploy during this story; only static validation/check mode if safe.
- Update implementation docs/README only where necessary for operation.

## Definition of Done

- `ansible-playbook --syntax-check` passes for both playbooks.
- `just` recipes are discoverable and use devbox/rtk conventions.
- Validation checks are read-only and do not expose the API key.
- Deployment command is ready for the orchestrator's later live deployment
  phase once vault handoff is confirmed.
