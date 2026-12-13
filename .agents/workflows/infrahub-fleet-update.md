---
workflow: "Fleet Update Orchestrator"
slug: "infrahub-fleet-update"
description: "Single operator-facing workflow for fleet maintenance. Orchestrates host packages, upstream container images, locally built images, canonical git/PR/submodule promotion, publishing, deployment, and verification. The older host-update and container-update documents are implementation lanes, not separate fleet entrypoints."
use: "Use for any fleet-wide update, periodic maintenance, container refresh, host package refresh, local registry image refresh, or investigation of obsolete software running inside a container. This is the primary entrypoint; use lane documents only for implementation details or narrowly scoped single-lane work."
date:
  created: "2026-12-06"
  updated: "2026-12-13"
  last-used: "2026-12-06"
see-also:
  - file: "infrahub-host-update-all.md"
    relationship: "implementation-lane"
    description: "Host package lane: macOS nix/brew, Linux apt/dnf, Windows winget, devbox lockfiles. Does not cover containers."
  - file: "infrahub-update-all.md"
    relationship: "implementation-lane"
    description: "Container image lane: running-container audit, upstream registry comparison, pinned image variables, redeploy verification. Does not own locally built image refreshes."
  - file: "infrahub-local-image-builds.md"
    relationship: "implementation-lane"
    description: "Local image build lane: build dependency ordering, cache invalidation, registry publishing, and version verification for locally built images."
  - file: "infrahub-git.md"
    relationship: "implementation"
    description: "Git workflow for infrahub and client submodules. The canonical merge gate in this orchestrator is authoritative for update-driven deployments."
  - skill: "ansible"
    relationship: "implementation"
    description: "Ansible rules for all deployment and validation work."
  - skill: "git-repository-management"
    relationship: "implementation"
    description: "Checkpoint, commit, secret-scan, and rollback-tag mechanics."
---

# Workflow: Fleet Update Orchestrator

This is the **single operator-facing workflow** for fleet updates. It exists so
that no artifact class falls between workflows:

- host operating-system and package-manager updates;
- upstream container image updates;
- locally built container image updates;
- Ansible/deployment configuration updates;
- registry publishing, deployment, and post-deploy version verification.

`infrahub-update-all.md` and `infrahub-host-update-all.md` are implementation
lanes. Do **not** run them as independent fleet-wide entrypoints. If their
inventory, sequencing, or commit instructions conflict with this orchestrator,
this orchestrator wins.

## Non-Negotiable Rules

1. **One fleet audit.** Inventory every relevant host class: cloud, Windows
   Docker, macOS, and localnet hosts that are in scope. Never audit only the
   OCI inventory and call it a fleet update.
2. **One artifact taxonomy.** Classify every update target as host package,
   upstream image, locally built image, local registry image, or repo-managed
   configuration. Local images must not be silently skipped.
3. **No deployment from an unmerged topic branch.** Deployment must use the
   canonical `master` state after all required PRs have merged.
4. **Submodule-first promotion.** Client submodule changes must be committed,
   pushed, PR'd, merged into the submodule's `master`, and then represented as
   a parent-repo gitlink bump through the parent PR flow.
5. **Refresh local master before deployment.** After PR merge, update the
   local checkout/worktree that has `master`, run `git pull --ff-only`, update
   submodules, verify cleanliness, and deploy from that state.
6. **Never push directly to `master`.** Use topic branches and PRs in both the
   parent repo and every client submodule.
7. **Publishing is deployment-adjacent.** Do not push mutable registry tags
   such as `:latest` until the Canonical Merge Gate is complete.
8. **Health is not freshness.** Verification must include actual software
   versions where available, not only container health or process liveness.
9. **No secrets in output.** Follow the secret-redaction rules in the lane
   documents and root `AGENTS.md`.
10. **No ad-hoc host mutation.** Use Ansible for host/container mutation unless
    the root Host Mutation Policy explicitly allows the action.

## Policy: Critical Security Patch Auto-Deploy

A **critical security patch** is an official vendor or upstream fix for a
vulnerability that is applicable to the deployed artifact, version,
configuration, and exposure, and for which the audit records evidence of
either:

- a Critical-severity CVE/vendor advisory; or
- a High-severity CVE/vendor advisory with evidence of active exploitation or
  a remote unauthenticated exploit path in the deployed configuration.

A generic "security update" label, a scanner finding without applicability
analysis, or an advisory whose vulnerable feature/provider/configuration is not
deployed does not qualify.

For a critical security patch:

1. The routine two-day release-age gate does not apply.
2. After the evidence-backed audit, source-of-truth validation, rollback
   evidence, and Canonical Merge Gate pass, the patch should auto-deploy
   without a separate production-impact user-confirmation step.
3. Deployment must remain scoped or staged to the affected hosts/services and
   must use the committed Ansible deployment path.
4. Verification, post-deploy evidence, rollback instructions/tags, and final
   reporting remain mandatory.
5. This exception does not bypass authentication, branch protection/checks,
   PR/merge requirements, secret-handling rules, or the prohibition on
   unrelated drift and unscoped changes, and it does not authorize non-Ansible
   host mutations.
6. Auto-deploy covers installing the scoped patch; it does not automatically
   authorize reboots or unrelated high-blast-radius actions, which still follow
   their normal gates.

## Lane Ownership Matrix

| Artifact or action | Owning lane/reference | Examples |
|---|---|---|
| macOS host packages | `infrahub-host-update-all.md` | nixpkgs, nix-darwin, Homebrew |
| Linux host packages | `infrahub-host-update-all.md` | apt, dnf, unattended security updates |
| Windows host packages | `infrahub-host-update-all.md` | winget, Docker Desktop, Windows Update review |
| devbox projects | `infrahub-host-update-all.md` | `devbox.json`, `devbox.lock` |
| Ansible-managed host software | `infrahub-host-update-all.md` | version-pinned desktop apps, script-installed CLIs, pinned role software |
| Upstream images | `infrahub-update-all.md` | `traefik`, `authelia`, `tailscale`, `postgres` |
| Floating upstream tags | `infrahub-update-all.md` | `:latest` upstream images with registry digest comparison |
| Locally built images | `infrahub-local-image-builds.md` | `localnet-proxy-tor`, `localnet-base-alpine`, `localnet-dns-*` |
| Local registry publication | `infrahub-local-image-builds.md` | `<local-registry>/<image>:latest` |
| Ansible variables/playbooks | Root `AGENTS.md`, ansible skill | pinned image tags, role defaults, inventory vars |
| Deployment sequencing | This orchestrator | build → publish → pull/recreate → validate |
| Git/PR/submodule gate | This orchestrator | submodule PR → parent gitlink PR → refresh master |

## Prerequisites

1. Read root `AGENTS.md`, especially:
   - Architectural Invariants;
   - Submodule Workflow;
   - Host Mutation Policy;
   - Deployment Workflow Rule;
   - secret handling and vault handoff rules.
2. Read `shared/active/02-config/ansible/AGENTS.md`.
3. Read the relevant client submodule `AGENTS.md` before touching that
   submodule.
4. Source the environment helper once per shell:

   ```bash
   source scripts/ensure-env.sh
   ```

5. Use devbox for project tools:

   ```bash
   devbox run -- <command>
   ```

6. Vault password file: `~/.ansible/vault_password`.
7. Do not edit vault contents directly. Use the vault handoff procedure from
   root `AGENTS.md`.

## Phase 0: Scope, Cleanliness, and Checkpoint

### 0a. Initialize and inspect repositories

From the infrahub parent repo:

```bash
git status --short --branch
git submodule update --init --recursive
git submodule status --recursive

for d in levonk; do
  if [ -d "$d/.git" ] || [ -f "$d/.git" ]; then
    echo "--- $d ---"
    git -C "$d" status --short --branch
  fi
done
```

A leading `-` in `git submodule status` means uninitialized; initialize it. A
leading `+` means the submodule is not at the parent-recorded gitlink. Stop and
reconcile before proceeding.

If either the parent or a submodule is dirty, do not mix existing user work
with update work. Ask whether to commit it as a separate checkpoint, stash it,
or abort.

### 0b. Create rollback tags

Once clean, create pre-update tags in the parent and each affected client
submodule:

```bash
STAMP="$(date -u +%Y/%m/%d)"
git tag -a "tags/updates/$STAMP/fleet-update-pre" \
  -m "Pre-update checkpoint: fleet update workflow"

for d in levonk; do
  if [ -d "$d/.git" ] || [ -f "$d/.git" ]; then
    git -C "$d" tag -a "tags/updates/$STAMP/fleet-update-pre" \
      -m "Pre-update checkpoint: fleet update workflow" || true
  fi
done
```

If a tag already exists for the same day, add a time suffix.

### 0c. Inventory every host class

Use the live inventories; do not assume the examples are current:

```bash
# Cloud / OCI
devbox run -- ansible-inventory \
  -i levonk/active/02-config/ansible/inventories/oci.yml \
  --list-hosts

# Windows Docker Desktop hosts
devbox run -- ansible-inventory \
  -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  --list-hosts

# macOS hosts
devbox run -- ansible-inventory \
  -i levonk/active/02-config/ansible/inventories/macos-hosts.yml \
  --list-hosts

# Localnet hosts, when in scope
devbox run -- ansible-inventory \
  -i levonk/active/02-config/ansible/inventories/localnet.yml \
  --list-hosts
```

Record the actual inventories and groups in the audit report. A fleet update
that omitted an inventory must say so explicitly and be treated as scoped, not
fleet-wide.

## Phase 1: Audit All Lanes

Run the three lanes and produce one combined report.

### 1a. Host package lane

Use the audit portions of `infrahub-host-update-all.md` for:

- macOS nixpkgs/nix-darwin/Homebrew;
- Linux apt/dnf;
- Windows winget;
- devbox lockfiles;
- Ansible-managed host software (version pins and script-installed CLIs —
  section 2g/3e of the host lane).

Record which ecosystems cannot enforce the two-day release-age policy for
routine updates.

### 1b. Upstream container image lane

Use the registry comparison portions of `infrahub-update-all.md`, but with the
orchestrator's inventory scope. Enumerate containers on every Docker host in
scope, including Windows Docker hosts. Do not use the OCI inventory as the only
container inventory.

For every container, classify the image as:

| Class | Meaning | Lane action |
|---|---|---|
| Pinned upstream | Registry image with a version tag controlled by Ansible | Compare upstream versions, update pin if approved |
| Floating upstream | Registry image using `:latest` or another mutable tag | Compare local digest with remote digest, pull/recreate if stale |
| Locally built | Dockerfile in this repo, usually pushed to local registry | Use local image build lane |
| Local registry | Image name points at the local registry | Use local image build lane |
| Unknown/manual | Cannot map image to repo or registry source | Report as an unmanaged asset |

### 1c. Local image build lane

Use `infrahub-local-image-builds.md` to audit locally built images. At minimum:

1. List images known to the build pipeline:

   ```bash
   scripts/build-and-push-images.sh --list
   ```

2. Build the dependency graph from `FROM localnet-base-*` references.
3. Compare running container image names/digests with registry manifests.
4. Check whether the image's embedded package versions are obsolete or
   security-flagged. For example, Tor freshness is the Tor daemon version
   inside the container, not the container's health:

   ```bash
   docker exec tor-exit tor --version
   ```

   On Windows Docker hosts, run the equivalent read-only command through the
   same Docker connection pattern used by the deployment role, or inspect via
   Ansible.
5. Check whether the Dockerfile base distribution can even provide the target
   version. Example: if `localnet-base-alpine` is pinned to an Alpine branch
   whose `tor` package is `0.4.9.11`, no amount of cache-busting rebuilds will
   produce Tor `0.4.9.18`; the base image must move to a suitable branch first.

### 1d. Produce the combined audit report

Group findings by lane and severity:

1. up to date;
2. update available and age-approved;
3. update available but too fresh;
4. update available but release age is unverifiable;
5. obsolete/vulnerable software embedded in a local image;
6. unmanaged/manual asset requiring user decision;
7. blocked by missing secret, missing image, or broken deployment path.

Present the report before mutating hosts or publishing artifacts. The report
must identify which changes require repo edits, which require registry
publication, which require host package updates, and which require container
recreation.

## Phase 2: Plan and Confirm

Create an execution plan ordered by dependency:

1. repo configuration edits;
2. non-deploying lint/static validation;
3. canonical merge gate;
4. local image build and registry publication;
5. host package updates;
6. upstream image pulls/recreation;
7. local image redeployment;
8. validation and reporting.

Host OS updates and container updates may be parallelized only when they do not
share a failure domain. Do not update a Docker host OS and recreate critical
containers on that same host at the same time unless the user accepts the
combined blast radius.

Get user confirmation for:

- package-manager updates whose release age cannot be verified;
- reboots or kernel updates;
- Windows Update installation;
- changes with production impact;
- any non-Ansible host mutation.

Critical security patches that meet the Critical Security Patch Auto-Deploy
policy are standing exceptions to the release-age and scoped patch-installation
confirmation gates, including production-impact confirmation for the patch:
once their evidence, validation, rollback evidence, and Canonical Merge Gate
are complete, deploy them without another confirmation step. Still record the
evidence and scope in the plan. This exception does not authorize unrelated
drift, unscoped changes, or non-Ansible mutation. Auto-deploy covers patch
installation only; reboots and other separate high-blast-radius actions still
follow their normal gates.

## Phase 3: Implement Repo Changes Without Deploying

Make required source/config changes on topic branches. Depending on scope this
may include:

- pinned upstream image tags in client `group_vars`/`host_vars`;
- Dockerfile base-image branches or package pins;
- `scripts/build-and-push-images.sh` behavior;
- flake/devbox lockfiles;
- Ansible validation checks.

Rules:

- Edit client submodule files only inside that submodule.
- Edit shared files in the parent repo.
- Do not commit directly to `master` in either repository.
- Do not publish registry tags or run deployment playbooks from this topic
  branch state.
- Run non-deploying validation now: YAML parsing, shell syntax, ansible syntax
  or lint where available, and local build checks that do not publish mutable
  registry tags.

If validation requires building an image, prefer a local/non-pushing build or a
non-mutable test tag. The shared registry `:latest` tag must not be updated
before the Canonical Merge Gate.

## Phase 4: Canonical Merge Gate — Mandatory Before Publish or Deployment

This gate implements the required order: **commit → PR → merge into master →
update local master → update submodules → deploy**.

### 4a. Promote client submodule changes first

For each dirty client submodule such as `levonk`:

```bash
cd levonk
git fetch origin
git status --short --branch

# The work should already be on a topic branch. If starting fresh:
# git switch --no-track -c <topic-branch> origin/master

git push -u origin <topic-branch>
gh pr create --fill
gh pr merge --merge   # or the repository-required merge method; never bypass checks

git fetch origin
git switch master
git pull --ff-only
git status --short --branch
```

Do not bypass branch protection. If `gh pr merge` requires checks, wait for
them or use the repository's approved auto-merge mechanism.

### 4b. Promote the parent repo, including submodule gitlink bumps

Return to the parent repo:

```bash
cd ..

# If a submodule merged, stage the new gitlink:
git add levonk

# Stage parent-repo changes explicitly; never use bare `git add -A` in a dirty
# repository without reviewing the file list.
git add <parent-files>

git commit -m "<concise parent commit message>"
git push -u origin <parent-topic-branch>
gh pr create --fill
gh pr merge --merge   # or the repository-required merge method; never bypass checks
```

Commit order is always: submodule commit/PR/merge first, then parent gitlink
and parent files in the parent PR.

### 4c. Refresh the local master checkout

Find where `master` is checked out:

```bash
git worktree list
```

Update the worktree that actually has `master` checked out. Do not force-move a
branch that is checked out elsewhere.

```bash
cd <worktree-with-master>
git fetch origin
git switch master
git pull --ff-only
git submodule update --init --recursive
git status --short --branch
git submodule status --recursive
```

Mandatory proof before deployment:

- parent `HEAD` equals `origin/master`;
- parent worktree is clean;
- every required submodule is initialized;
- every required submodule is at the parent-recorded gitlink;
- submodule worktrees are clean;
- no submodule status line has a leading `+` or `-`.

If the current session is in a topic-branch worktree, do not deploy from that
worktree. Deploy from the refreshed `master` checkout/worktree, or create a
clean deployment worktree at `origin/master`.

### 4d. Exceptions

There are no exceptions for deployment-impacting changes. If no repo files were
changed, still verify that local `master` and submodules are current before
deploying. If an emergency requires bypassing this gate, stop and obtain
explicit user approval for that exact bypass. Critical Security Patch
Auto-Deploy is not an exception to this merge gate; it removes only the
routine release-age and separate production-impact confirmation gates after
the canonical state is merged and refreshed.

## Phase 5: Build and Publish Locally Built Images

Only after Phase 4:

1. Build base images before dependents.
2. Use cache controls appropriate to the reason for the build.
3. Push multi-arch images to the local registry.

For a security/package freshness refresh, use the dependency-aware,
cache-busting path:

```bash
scripts/build-and-push-images.sh \
  --force --pull --no-cache --with-deps \
  localnet-base-alpine localnet-proxy-tor
```

For all locally built images:

```bash
scripts/build-and-push-images.sh \
  --force --pull --no-cache --with-deps --all
```

Meaning of the flags:

- `--force`: ignore the repository's context-hash shortcut;
- `--pull`: refresh mutable base-image references;
- `--no-cache`: rerun package installation/update layers;
- `--with-deps`: build local `localnet-base-*` dependencies before dependents.

`--force` alone is not a package refresh. It bypasses only the repo's context
hash cache; buildx may still reuse an old `RUN apk add ...` layer. For package
freshness, use `--pull` and `--no-cache` as well.

Record image names, platforms, resulting digests/manifests, and any cache
shortcomings in the update report.

## Phase 6: Deploy Approved Updates

Deploy only from the refreshed canonical `master` state. Critical security
patches that meet the Auto-Deploy policy count as approved once their required
audit evidence, validation, rollback evidence, and Canonical Merge Gate are
complete; do not pause them for a separate production-impact confirmation.

### 6a. Host packages

Use the apply portions of `infrahub-host-update-all.md`:

- macOS nix-darwin activation;
- Linux apt/dnf upgrades;
- Windows winget upgrades;
- devbox lock updates.

Do not reboot production hosts automatically. Schedule reboots with the user.

### 6b. Upstream container images

Use the deployment portions of `infrahub-update-all.md`:

- pull approved images;
- run the correct Ansible playbooks/tags;
- recreate containers through Ansible-managed paths;
- never use docker compose for deployment.

### 6c. Windows exit-node containers

For Windows NordVPN/Tor exit nodes, use the committed playbook path:

```bash
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/deploy-windows-exit-nodes.yml \
  --vault-password-file ~/.ansible/vault_password
```

The `vpn-tor-windows` role pulls the local registry image and recreates the
containers. It cannot make a stale registry image new; Phase 5 must already
have published the refreshed image.

## Phase 7: Verify Freshness and Health

Verification has two dimensions.

### 7a. Health

- host services are healthy;
- `systemctl --failed` is clean where applicable;
- Docker containers are running and healthy;
- Ansible validation playbooks pass;
- key HTTP/TCP health endpoints respond.

### 7b. Freshness

Check actual versions where the service exposes them. Examples:

```bash
# Tor example — target must be a directory-authority-recommended version
docker exec tor-exit tor --version

# Generic examples
docker exec <container> <binary> --version
winget upgrade --include-unknown
brew outdated
apt list --upgradable
dnf check-update
```

Do not mark the update complete when a container is healthy but still running
the obsolete version that triggered the update.

## Phase 8: Post-Update Tags and Report

After verification:

1. Create post-update tags in the parent and affected client submodules:

   ```bash
   STAMP="$(date -u +%Y/%m/%d)"
   git tag -a "tags/updates/$STAMP/fleet-update-post" \
     -m "Post-update checkpoint: fleet update workflow completed"
   ```

2. Push tags if that is the repo's normal practice.
3. Confirm both repos are clean.
4. Produce a report containing:
   - updated hosts/images/packages;
   - held-back items and why;
   - obsolete embedded versions fixed or still outstanding;
   - registry images published;
   - playbooks run;
   - verification evidence, including versions;
   - pre/post rollback tag names;
   - follow-up issues.

If verification fails, use the rollback procedure from `infrahub-update-all.md`
and do not create a success post-update tag.

## Do Not

- Do not treat `infrahub-update-all.md` or `infrahub-host-update-all.md` as
  independent fleet-wide entrypoints.
- Do not audit only `oci.yml` and call the result fleet-wide.
- Do not skip local builds merely because they are not upstream registry images.
- Do not rely on `:latest` pulls to update a locally built image if the local
  registry still contains an old build.
- Do not treat the build script's context hash as proof of package freshness.
- Do not use `--force` as a substitute for `--pull --no-cache` when refreshing
  distro package contents.
- Do not deploy or publish mutable registry tags from an unmerged topic branch.
- Do not push directly to `master` in the parent or any client submodule.
- Do not deploy before refreshing local `master` and submodules after merge.
- Do not use docker compose for deployment.
- Do not print or store secret values in reports, logs, commits, or handoffs.

## Quick Reference

```bash
# Inventory examples — use live client paths
devbox run -- ansible-inventory -i levonk/active/02-config/ansible/inventories/oci.yml --list-hosts
devbox run -- ansible-inventory -i levonk/active/02-config/ansible/inventories/windows-docker.yml --list-hosts
devbox run -- ansible-inventory -i levonk/active/02-config/ansible/inventories/macos-hosts.yml --list-hosts
devbox run -- ansible-inventory -i levonk/active/02-config/ansible/inventories/localnet.yml --list-hosts

# Canonical state proof before deployment
git fetch origin
git rev-parse HEAD origin/master
git status --porcelain
git submodule update --init --recursive
git submodule status --recursive

# Local image security/package freshness refresh
scripts/build-and-push-images.sh \
  --force --pull --no-cache --with-deps \
  localnet-base-alpine localnet-proxy-tor

# Windows exit-node deployment
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/deploy-windows-exit-nodes.yml \
  --vault-password-file ~/.ansible/vault_password
```

## Context Declaration

### File Paths

- This workflow: `.agents/workflows/infrahub-fleet-update.md`
- Host package lane: `.agents/workflows/infrahub-host-update-all.md`
- Upstream container lane: `.agents/workflows/infrahub-update-all.md`
- Local image build lane: `.agents/workflows/infrahub-local-image-builds.md`
- Local image build script: `scripts/build-and-push-images.sh`
- Windows exit-node playbook: `shared/active/02-config/ansible/playbooks/deploy-windows-exit-nodes.yml`
- Windows Tor role: `shared/active/02-config/ansible/roles/vpn-tor-windows/`
- Shared infrastructure vars: `shared/active/02-config/ansible/infrastructure/`
- Client infrastructure overrides: `levonk/active/02-config/ansible/infrastructure/`

### Project Information

- Parent repository: infrahub
- Client submodule example: `levonk`
- Canonical branch: `master`
- Deployment source of truth: merged `master` plus parent-recorded submodule gitlinks
