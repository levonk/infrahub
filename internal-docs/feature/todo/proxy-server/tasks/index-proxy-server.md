# Task Index: ProxyFarm proxy-server deployment

**PRD**: `../feat-20261224-proxy-server.md`
**Research**: `internal-docs/research/service/proxy-server/`
**Implementation guide**: `.agents/workflows/infrahub-add-new-service.md`

## Stories

| Story ID | Title | Phase | Status | Parallel-safe | Dependencies | Dependants | Branch |
|---|---|---:|---|---|---|---|---|
| 01-001 | Pinned hardened container image and build pipeline | 01 | [ ] Todo | true | — | 03-001 | `feature/current/proxy-server/story-01-001-image-packaging` |
| 02-001 | Infrastructure variables, service catalog, DNS metadata | 02 | [x] Done | true | — | 03-001, 04-001, 05-001 | `feature/current/proxy-server/story-02-001-infra-catalog` |
| 03-001 | `proxy-proxyfarm` Ansible role for Windows Docker host | 03 | [ ] Todo | false | 01-001, 02-001 | 04-001, 05-001 | `feature/current/proxy-server/story-03-001-ansible-role` |
| 04-001 | Windows Traefik routing and Cloudflare DNS wiring | 04 | [ ] Todo | false | 02-001, 03-001 | 05-001 | `feature/current/proxy-server/story-04-001-traefik-dns` |
| 05-001 | Deploy/validate playbooks and just recipes | 05 | [ ] Todo | false | 03-001, 04-001 | — | `feature/current/proxy-server/story-05-001-playbooks-recipes` |

## Notes

- Internal service name: **proxyfarm**. Upstream repository name remains
  `proxy-server`.
- Each story executes in its own execution-gate worktree and merges back to
  `levonk/20261224-proxy-server` with `--no-ff` after review.
- Stories 01 and 02 are parallel-safe because their owned paths are disjoint.
- Vault handoff is required before live deployment but not before code:
  `vault_proxyfarm_api_key`.
- Live deployment is a separate post-implementation workflow phase after
  validation and user vault confirmation.

## Status legend

- `[ ]` Todo
- `[~]` In-Progress
- `[x]` Done
- `[!]` Blocked
