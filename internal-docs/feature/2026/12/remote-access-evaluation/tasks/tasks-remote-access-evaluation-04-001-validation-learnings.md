---
story_id: "04-001"
story_title: "End-to-end validation, deployment verification, and remote-access learnings"
story_name: "validation-learnings"
prd_name: "remote-access-evaluation"
prd_file: "internal-docs/feature/2026/12/remote-access-evaluation/prd.md"
phase: 4
parallel_id: 3
branch: "feature/current/execute-upsert/04-001-validation-learnings"
status: "todo"
assignee: ""
reviewer: ""
dependencies: ["02-001", "03-001"]
parallel_safe: false
modules: ["validation", "deployment-verification", "documentation", "learnings"]
priority: "MUST"
risk_level: "medium"
tags: ["remote-access", "validation", "verification", "learnings", "documentation"]
due: "2026-12-24"
created_at: "2026-12-24"
updated_at: "2026-12-24"
---

## Summary

Perform the end-to-end validation and user-approved deployment verification of
the experimental KuKu Remote and MeshCentral services, then document the
operational learnings: resolved image digests, enrollment automation outcomes,
backup verification results, macOS TCC steps, platform constraints, and whether
the experiment is viable as a complement/alternative to the RustDesk baseline.

## Current State

- Stories 02-001 and 03-001 are planned but not implemented yet.
- RustDesk remains the normal baseline and must not be changed.
- KuKu relay and MeshCentral server are experimental central services on `dtop202311`.
- Experiment endpoints are `dtop202311` (Windows x64) and `lzkmbp2018` (Intel macOS).
- This story is the only story that may perform comprehensive verification after explicit host-mutation approval.

## Scope

In scope:

- Read-only pre-deployment validation and user-approved deployment verification.
- `validate-kuku.yml` and/or `validate-meshcentral.yml` playbooks if warranted by repo validation conventions.
- Post-deployment connectivity/service checks over Tailscale/LAN.
- Container recreate persistence test for MeshCentral.
- Backup artifact verification for MeshCentral.
- Client/agent enrollment verification on both endpoints.
- `internal-docs/feature/2026/12/remote-access-evaluation/learnings.md` creation.
- Updates to research/PRD/task status only where implementation facts differ.

Out of scope:

- Changing RustDesk, Sunshine/Moonlight, or unrelated services.
- Public exposure, Traefik, Cloudflare DNS, or WAN testing.
- Broad refactors or unrelated catalog churn.
- Deleting MeshCentral volumes or relay state during normal validation.

## Sub-Tasks

- [ ] Confirm stories 02-001 and 03-001 are complete and merged/integrated into the execution branch.
- [ ] Run static validation for all new playbooks/roles.
- [ ] Obtain explicit user approval before any host-mutating deployment or container recreate.
- [ ] Deploy/verify KuKu relay and clients using the playbooks from 02-001.
- [ ] Deploy/verify MeshCentral server and agents using the playbooks from 03-001.
- [ ] Add validation playbooks if checks are reusable beyond one-off deployment output.
- [ ] Verify KuKu relay listens on the configured TCP and UDP port and clients can connect over Tailscale/LAN.
- [ ] Verify MeshCentral HTTPS responds on the configured port, first admin login works, and both agents enroll/appear in the web UI.
- [ ] Perform the MeshCentral persistence test: recreate the container without deleting volumes; verify server identity/device state survives and agents remain visible.
- [ ] Verify backup artifact existence, non-zero size, archive readability, and the designed restore path. Do not perform a destructive restore unless explicitly approved.
- [ ] Capture macOS TCC manual steps actually required on `lzkmbp2018`, including exact permission categories and whether restart was needed.
- [ ] Record resolved image tags/digests and client/agent versions.
- [ ] Record enrollment automation outcome: what was fully automated, what needed manual intervention, and why.
- [ ] Record Windows x64 results and explicitly restate that KuKu has no official Windows ARM64 artifact.
- [ ] Record ARM compatibility facts without claiming untested support.
- [ ] Create `internal-docs/feature/2026/12/remote-access-evaluation/learnings.md` using the structure below.
- [ ] Update the task index/PRD status truthfully after validation.

## Required Learnings File Structure

Create `internal-docs/feature/2026/12/remote-access-evaluation/learnings.md` with at least:

```markdown
# Learnings: Remote Access Evaluation

## Deployment Summary
## Resolved Artifacts (images, tags, digests, client/agent versions)
## KuKu Remote Outcome
## MeshCentral Outcome
## Enrollment Automation Results
## Persistence and Backup Verification
## macOS TCC Manual Steps
## Platform/ARM Compatibility Notes
## Security and Exposure Verification
## Operational Recommendation
## Follow-Ups
```

## Acceptance Criteria

- Given completed implementation stories, when validation runs, then all syntax/lint checks pass and any unavoidable failures are documented with root cause.
- Given explicit deployment approval, when KuKu is verified, then relay TCP and UDP connectivity, endpoint client configuration, and a controlled remote session are confirmed or the exact blocker is documented.
- Given explicit deployment approval, when MeshCentral is verified, then HTTPS availability, admin login, agent enrollment, device visibility, and remote control capability are confirmed or the exact blocker is documented.
- Given a MeshCentral container recreate without volume deletion, when verification completes, then server identity and agents persist; if they do not, the deployment is not considered successful.
- Given backup verification, when complete, then backup artifacts are non-empty/readable and the restore procedure is documented well enough for an operator to execute.
- Given macOS validation, when complete, then manual TCC steps are recorded exactly and no automated claim of privacy approval is made.
- Given final documentation, when `learnings.md` is inspected, then it contains resolved digests/versions, automation outcomes, backup evidence, ARM caveats, security exposure confirmation, and an operational recommendation.
- Given security requirements, when final verification completes, then neither service has public Traefik/Cloudflare/WAN exposure.

## Test Plan

Static validation examples (adjust to actual playbook paths):

```bash
source scripts/ensure-env.sh
just ansible-lint
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/deploy-kuku-relay.yml --syntax-check \
  --vault-password-file ~/.ansible/vault_password
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/deploy-meshcentral-server.yml --syntax-check \
  --vault-password-file ~/.ansible/vault_password
```

Verification categories:

- TCP connect to KuKu relay port and evidence of UDP listener/binding.
- KuKu client configuration and controlled session test.
- HTTPS response from MeshCentral over Tailscale/LAN.
- MeshCentral admin login and device list evidence.
- MeshCentral container recreate persistence test.
- MeshCentral backup artifact verification.
- No public Traefik router/service and no Cloudflare DNS records for either service.

## Observability

- Preserve command outputs/status evidence in the story execution notes or learnings file without secrets.
- Record image IDs/digests and container recreate timestamps.
- Record manual user-attested TCC completion separately from automated checks.

## Compliance

- Host mutations require explicit user approval.
- Validation playbooks should be read-only unless explicitly labeled otherwise.
- No Docker Compose.
- No hardcoded ports/IPs outside infra vars.
- No plaintext secrets in validation output or docs.
- MeshCentral in-app updater must not be used.
- No destructive volume deletion during validation.

## Risks & Mitigations

- **Validation destroys state accidentally**: use read-only checks by default; recreate test must preserve volumes and be explicitly approved.
- **False confidence from container health alone**: validate actual client/agent behavior, not merely running containers.
- **MeshCentral agent orphaning**: prioritize persistence/backup evidence; stop rollout if persistence fails.
- **TCC ambiguity**: separate automated installation success from manual privacy grant completion.
- **Scope creep into baseline remote access**: do not alter RustDesk or Sunshine/Moonlight.

## Dependencies & Sequencing

- **Dependencies**: 02-001 and 03-001.
- **Dependants**: feature completion/holistic review.
- **Parallel-safe**: false; this is the integration and verification gate.

## Rollback

If validation fails materially:

1. Stop further endpoint enrollment.
2. Disable/uninstall endpoint clients/agents if they are unstable or untrusted.
3. Stop experimental containers.
4. Preserve MeshCentral `meshcentral-data` and backups for diagnosis unless the user explicitly instructs deletion.
5. Preserve KuKu relay volume by default; delete only after explicit approval.
6. Document whether rollback leaves RustDesk baseline unaffected (it must).

## Definition of Done

- End-to-end validation is complete or every blocker is documented with root cause and next action.
- `learnings.md` exists and is complete.
- Story index and PRD status reflect actual state.
- No unapproved host mutation or destructive volume operation occurred.

## STOP Conditions

- User does not approve host mutation/deployment verification.
- MeshCentral persistence or backup verification fails.
- Either service requires public exposure to function in the experiment.
- Required manual vault/TCC steps remain incomplete.
- Validation reveals contradiction with upstream platform support that invalidates the experiment design.

## Maintenance Notes

- Re-run verification after any image/client/agent upgrade.
- Re-test backup restore readiness after MeshCentral upgrades.
- Treat KuKu as pre-1.0 and re-read release notes before updating.
- Keep the services Tailscale/LAN-only unless a new explicit ADR/PRD changes exposure policy.

## Commit Conventions

- Commit subject: `test(remote-access): validate experimental KuKu and MeshCentral deployment`
- Body: list validation commands, host-mutation approvals, verification evidence, and learnings documentation.

## Changelog

- 2026-12-24: Story created from remote-access-evaluation PRD.
