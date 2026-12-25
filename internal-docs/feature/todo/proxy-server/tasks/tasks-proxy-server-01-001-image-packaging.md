---
story_id: "01-001"
story_title: "Create pinned hardened ProxyFarm container image and build pipeline entry"
story_name: "image-packaging"
prd_name: "proxy-server"
prd_file: "internal-docs/feature/todo/proxy-server/feat-20261224-proxy-server.md"
phase: 1
parallel_id: 1
branch: "feature/current/proxy-server/story-01-001-image-packaging"
status: "todo"
dependencies: []
parallel_safe: true
modules: ["container", "dockerfile", "pnpm", "security-hardening"]
priority: "MUST"
risk_level: "high"
tags: ["container", "dockerfile", "pnpm", "proxyfarm"]
create-date: "2026-12-24"
update-date: "2026-12-24"
---

## Summary

Create the locally built image source under
`shared/active/03-container/services/proxy/proxyfarm/` and register it in
`scripts/build-and-push-images.sh`. The image packages pinned upstream
`samiahraf/proxy-server`, builds the React console reproducibly, and applies a
small hardening patch.

## Required implementation

- Multi-stage Dockerfile using Node 22+ for frontend build and Python 3.12 slim
  for runtime.
- Fetch upstream archive for commit
  `b268b7419313b83d1b26f473ab478b2e54b5b63d`; verify SHA256
  `9960d9a17a667353c8b8c10c520b41f6ca953c3ded29fb9e005b51b8b6e20653`.
- Commit a pnpm lockfile generated from the upstream console dependency set.
- Commit `pnpm-workspace.yaml` with only the validated setting:
  `allowBuilds: { esbuild: true }`.
- Build frontend with `pnpm install --frozen-lockfile` and `pnpm run build`.
- Runtime runs as non-root, uses `/app/data`, and copies only required files.
- Patch `/api/check` in `web.py` to return a clear disabled/403 response.
  Keep the patch small and auditable; do not broad-rewrite upstream.
- Provide command/entrypoint flexibility for three runtime modes: `api`,
  `console`, and `scheduler`.
- Scheduler mode runs `scheduler.py run` immediately then every 900 seconds.
- Include image README documenting build modes, security posture, and update
  procedure.
- Add build entry to `scripts/build-and-push-images.sh` following the existing
  `image|dockerfile|context` format.
- Include a reference compose file only if useful as documentation; it must not
  be used for deployment.

## Definition of Done

- Dockerfile and supporting lock/config/patch files exist.
- Archive pin and SHA256 verification are present.
- pnpm frozen-lockfile build path is reproducible.
- `/api/check` hardening is visible and scoped.
- Build pipeline registration exists.
- No secrets, hardcoded client IPs, or deployment-specific domains are embedded
  in the image.
- Static validation of Dockerfile/scripts passes; if Docker is locally
  available, a build or targeted build-stage validation succeeds.
