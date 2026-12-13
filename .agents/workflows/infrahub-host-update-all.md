---
workflow: "Host Package Update Lane (macOS, Linux, Windows)"
slug: "infrahub-host-update-all"
description: "Implementation lane for auditing and updating OS-level host packages — nixpkgs/nix-darwin and Homebrew on macOS, distro packages on Linux, winget on Windows — honoring a >=2-day release-age policy where the ecosystem exposes dates, except qualifying critical security patches. This lane does not touch Docker containers and does not own fleet orchestration or the canonical merge gate."
use: "Use only when infrahub-fleet-update delegates host package work, or for narrowly scoped host-package-only maintenance. For fleet-wide updates or anything involving Docker images/containers, start with infrahub-fleet-update.md instead."
date:
  created: "2026-11-18"
  updated: "2026-12-13"
  last-used: "2026-12-06"
see-also:
  - file: "infrahub-fleet-update.md"
    relationship: "orchestrator"
    description: "Primary fleet-update workflow. Owns cross-inventory scope, upstream/local container image lanes, canonical merge gate, deployment order, and final verification."
  - file: "infrahub-update-all.md"
    relationship: "sibling-lane"
    description: "Upstream container image lane. This host lane skips Docker images entirely."
  - skill: "ansible"
    relationship: "implementation"
    description: "Playbook and ad-hoc command patterns for Linux/Windows host updates."
  - skill: "git-repository-management"
    relationship: "implementation"
    description: "Commit workflow for flake.lock / devbox.lock changes across infrahub and client submodules."
  - file: "infrahub-git.md"
    relationship: "sibling"
    description: "Git workflow for infrahub and client submodules. Run after this workflow to commit lockfile changes."
  - file: "nix-darwin-local-validation.md"
    relationship: "reference"
    description: "shared/active/08-docs/runbooks/nix-darwin-local-validation.md — darwin-rebuild verification and rollback."
---

# Workflow: Host Package Update Lane

Update OS-level packages on managed hosts: nixpkgs + Homebrew on macOS, distro
packages on Linux, and winget on Windows. **This lane does not touch Docker
containers or images.**

> **Orchestrator rule:** This document is an implementation lane, not the
> fleet-wide entrypoint. Use [`infrahub-fleet-update.md`](infrahub-fleet-update.md)
> for inventory scope, upstream/local container image lanes, the canonical
> commit/PR/master merge gate, deployment ordering, and final verification.
> Where this lane describes independent fleet operation or direct commit/tag
> steps, the orchestrator's sequencing supersedes those instructions.

## Prerequisites

1. Read the root [`AGENTS.md`](../../AGENTS.md) — devbox usage rules, vault
   handoff policy, submodule rules.
2. Read [`shared/active/02-config/ansible/AGENTS.md`](../../shared/active/02-config/ansible/AGENTS.md).
3. Read [`levonk/AGENTS.md`](../../levonk/AGENTS.md) — submodule workflow.
4. All shell interaction with tools MUST use:
   `cd ~/p/gh/levonk/infrahub && devbox run -- <command>`
5. Vault password file: `~/.ansible/vault_password`
6. SSH key for OCI server: `~/.ssh/lzkmbp2016-micro-oracle`

## Policy: Release Age Filter (>= 2 days)

**Prefer package versions released at least 2 days ago.** Critical security
patches are the only exception: if a patch meets the evidence-backed definition
in `infrahub-fleet-update.md`'s "Critical Security Patch Auto-Deploy" policy,
the two-day age gate does not apply and the patch should auto-deploy after the
canonical merge gate, scoped validation, rollback evidence, and required safety
checks. Routine updates and non-applicable security advisories do not qualify.

Enforcement varies by ecosystem — apply the strictest mechanism each one
offers:

| Ecosystem | Date source | Enforcement |
|-----------|-------------|-------------|
| nixpkgs (flake inputs) | Commit date on `nixpkgs-unstable` (GitHub API) | Pin flake input to newest commit with committer date <= today-2d |
| nix-darwin, treehouse, herdr inputs | Commit date on their default branches | Same pinning approach per input |
| devbox (nixpkgs pin in devbox.lock) | `devbox update` respects `minimumReleaseAge` if configured; otherwise pin nixpkgs ref | Check `devbox.json`/`devbox.lock` for a dated ref |
| Homebrew casks/formulae | **No publish-date API** | Cannot age-gate. Either accept latest on activation, or hold brew-managed updates by NOT triggering `darwin-rebuild` activation this run |
| Linux distro packages (apt/dnf) | Distro repos carry no per-package release dates | Rely on `unattended-upgrades`/`dnf-automatic` (already enabled) for security updates; full upgrades are best-effort — prefer `apt-get -s upgrade` review before applying |
| Windows winget | **No publish-date API** | Cannot age-gate. Review `winget upgrade` list and skip anything released "today" only if the user flags it |

**When an ecosystem cannot enforce the age filter, say so explicitly in the
audit report** and let the user decide per-host whether to proceed. For a
qualifying critical security patch, still document the age-verification limit,
but do not use release age alone to block the Auto-Deploy policy.

## Policy: Git Checkpoint and Rollback Tags

Same mechanism as `infrahub-update-all`: create pre-update and post-update
tags in both the `infrahub` parent repo and the `levonk` submodule so lockfile
and config changes can be rolled back.

- **Pre-update tag**: Phase 0, before any flake/lock edits.
- **Post-update tag**: Phase 5, after deploy + verification + commit.

```bash
cd ~/p/gh/levonk/infrahub
cd levonk
git tag -a "tags/updates/$(date -u +%Y/%m/%d)/host-update-pre" \
  -m "Pre-update checkpoint: host package update workflow"
cd ..
git tag -a "tags/updates/$(date -u +%Y/%m/%d)/host-update-pre" \
  -m "Pre-update checkpoint: host package update workflow"
```

Rollback uses `git-rollback.sh` from the `git-repository-management` skill —
see `infrahub-update-all.md` for the full procedure. For nix-darwin hosts,
rollback additionally means re-running `darwin-rebuild switch --rollback`
or switching to the previous generation.

## Policy: Secret Redaction

Same rules as `infrahub-update-all.md`: never copy secret values into audit
reports, handoffs, or commits. Package managers occasionally print env vars or
registry credentials in verbose output — filter `PASSWORD|PASS|SECRET|TOKEN|
KEY|CREDENTIAL|AUTH` patterns before recording anything.

## Phase 0: Pre-Update Git Checkpoint

Identical to `infrahub-update-all.md` Phase 0:

1. Check `git status --porcelain` in BOTH `~/p/gh/levonk/infrahub` and
   `levonk/` submodule.
2. If dirty: ask user to commit/stash, or commit as an approved checkpoint,
   or abort. Never mix user changes with update changes.
3. Create the pre-update tags shown above.
4. Record both tag names.

## Phase 1: Enumerate Hosts by OS

`[fork]` Build the host inventory from Ansible inventories:

```bash
cd ~/p/gh/levonk/infrahub

# macOS fleet (nix-darwin + Homebrew)
devbox run -- ansible-inventory \
  -i levonk/active/02-config/ansible/inventories/macos-hosts.yml \
  --list-hosts

# Linux cloud servers
devbox run -- ansible-inventory \
  -i levonk/active/02-config/ansible/inventories/oci.yml \
  --list-hosts

# Windows docker hosts
devbox run -- ansible-inventory \
  -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  --list-hosts

# Local/LAN hosts (if in scope)
devbox run -- ansible-inventory \
  -i shared/active/02-config/ansible/inventories/localnet.yml \
  --list-hosts
```

Known groups (verify against live inventory — do not assume):

| Group | Inventory | Hosts (as of 2026-11) |
|-------|-----------|------------------------|
| `macos_hosts` | `levonk/.../macos-hosts.yml` | lzkmbp2016 (x86, control machine), lzkmbp2018 (x86), lzkmm2026 (arm64) |
| `cloud_servers` | `levonk/.../oci.yml` | oci-cloud-server (+ KVM guests) |
| `windows_docker_hosts` | `levonk/.../windows-docker.yml` | dtop202311 |
| `localnet_hosts` | `shared/.../localnet.yml` | localnet-primary |

## Phase 2: Audit Current vs Latest (per OS)

### 2a. macOS — nixpkgs flake inputs

The client flake is `levonk/active/02-config/nix/darwin/flake.nix`. Inputs
to audit: `nixpkgs` (nixpkgs-unstable), `nixpkgs-x86-darwin` (26.05-darwin),
`nix-darwin`, `nix-darwin-x86`, plus overlay inputs `nixpkgs-tailscale`,
`treehouse`, `herdr`.

1. Read current locked revisions and their dates from `flake.lock`:

```bash
cd ~/p/gh/levonk/infrahub/levonk/active/02-config/nix/darwin
# lastModified per input tells you how stale each pin is
python3 -c "import json; [print(k, v.get('lastModified','?')) for k,v in json.load(open('flake.lock'))['nodes'].items() if 'lastModified' in v]"
```

2. Find the newest `nixpkgs-unstable` commit at least 2 days old:

```bash
CUTOFF=$(date -u -v-2d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '2 days ago' +%Y-%m-%dT%H:%M:%SZ)
curl -s "https://api.github.com/repos/NixOS/nixpkgs/commits?sha=nixpkgs-unstable&until=$CUTOFF&per_page=1" \
  | jq -r '.[0] | .sha + " " + .commit.committer.date'
```

Repeat per input branch (`nixpkgs-26.05-darwin`, nix-darwin default branch,
treehouse, herdr default branches).

### 2b. macOS — Homebrew

On each macOS host (or once — brew state is per-host, audit per host):

```bash
ssh -i ~/.ssh/lzkmbp2016-micro-oracle auser@<host> \
  "/opt/homebrew/bin/brew outdated --json=v2"   # arm64
# or /usr/local/bin/brew on x86
```

Record outdated formulae/casks. **Note in the report that brew has no
release-age data** — these will upgrade to latest on next activation.

### 2c. Linux — distro packages

Per Linux host:

```bash
# Debian/Ubuntu
devbox run -- ansible cloud_servers -m shell -a \
  "apt-get update -qq && apt list --upgradable 2>/dev/null" \
  --vault-password-file ~/.ansible/vault_password

# RHEL-family
devbox run -- ansible cloud_servers -m shell -a "dnf check-update" \
  --vault-password-file ~/.ansible/vault_password

# unattended-upgrades status (should already be enabled)
devbox run -- ansible cloud_servers -m shell -a \
  "systemctl is-enabled unattended-upgrades 2>/dev/null || systemctl is-enabled dnf-automatic 2>/dev/null" \
  --vault-password-file ~/.ansible/vault_password
```

### 2d. Windows — winget

Per Windows host over SSH (OpenSSH, inventory `windows-docker.yml`):

```bash
devbox run -- ansible windows_docker_hosts -m win_shell -a \
  "winget upgrade --include-unknown" \
  --vault-password-file ~/.ansible/vault_password
```

Also note Windows Update / PSWindowsUpdate as a manual step — do NOT
auto-install OS cumulative updates without user confirmation.

### 2e. devbox projects

Projects with `devbox.json` (this repo, dotfiles, others under `~/p/gh/levonk/`):

```bash
cd <project> && devbox update --dry-run 2>/dev/null || devbox update
```

`devbox update` bumps `devbox.json`/`devbox.lock` (nixpkgs pin). Check
whether the project pins a dated nixpkgs ref for age filtering.

### 2f. Ansible-managed host software

Software Ansible installs on hosts is only as current as its pins. Enumerate
every pinned or script-installed package across BOTH the parent repo and each
client submodule — never just one repo:

```bash
cd ~/p/gh/levonk/infrahub
# Windows system + desktop apps (winget pins, exe_installer versions, script_installer entries)
rg -n "windows_system_apps|windows_desktop_apps" -A2 levonk/active/02-config/ansible/inventories/ shared/active/02-config/ansible/
# Role-level version pins (orca desktop, sunshine, etc.)
rg -n "_version:|_tag:|installer_sha256" shared/active/02-config/ansible/roles/*/defaults/main.yml \
  levonk/active/02-config/ansible/inventories/group_vars/*.yml
```

Classify each entry:

| Type | Examples | Update mechanism |
|------|----------|------------------|
| `winget` app with `version` pin | an app pinned to an exact version in client inventory | Bump the pin (or remove it to float) after checking `winget show <id>` for the current version; age data unavailable — flag as unverifiable |
| `winget` app without pin | `Microsoft.WindowsTerminal`, `Vencord.Vesktop`, system-lane apps (Steam, browsers, OBS) | Covered by the normal winget lane (2d); no repo edit needed. Self-updating apps (Steam/Epic/OBS) are intentionally dual-tracked — their in-app updaters and the winget lane both move them forward |
| `winget` app with `pin_version` (gating pin) | `Audacity.Audacity` pinned to `3.*` | Do NOT report the held-back major upgrade as actionable drift — the pin is owner intent. Only audit within the pinned line (e.g. newer 3.x releases). To change the line, edit `pin_version` in inventory through the merge gate and re-run `--tags system-apps` |
| `exe_installer` app | `rustyfiles` with pinned version + sha256 | Check upstream releases (GitHub API); if a newer age-approved release exists, download it, compute the new sha256, and update BOTH `version`/`installer_url` and `installer_sha256` in the same edit — never one without the other |
| `script_installer` app | `devin-cli` (`static.devin.ai/cli/setup.ps1`), `pi` (`pi.dev/install.ps1`) | No pin exists — installs always fetch latest. Audit means: check the vendor release channel for the current version, compare with what is installed on the host (`<command> --version` over SSH), and re-run the desktop-apps install OR the vendor's own update mechanism if the host is behind. Record the vendor-version evidence in the report |
| Role-default pins | `desktop_orca_version` (Linux), sunshine, media pins | Check upstream per project; bump the role default or client override through the canonical merge gate, then redeploy the owning playbook |

The desktop-apps install script is presence-gated (`verify_command`,
`--no-upgrade`, existing-exe checks): it will NOT upgrade anything on its own.
Bumping a pin in the inventory is therefore a no-op until the upgrade path is
also executed — for winget apps the winget lane covers it; for
exe/script installers, plan the explicit upgrade (usually: vendor updater, or
uninstall/reinstall) as part of the same change.

### 2g. Generate Audit Report

Per host × package-manager, categorize:

1. **Up to date**
2. **Update available, age-filtered OK (>=2d)**
3. **Update available, too fresh (<2d)** — hold, record for follow-up
4. **Update available, age unverifiable** (brew, winget, apt/dnf) — flag for user decision

Present the report; get confirmation before Phase 3.

## Phase 3: Prepare and Apply Updates per OS

> **Sequencing override:** This phase contains both repo edits and host
> mutations. Under `infrahub-fleet-update.md`, perform repo edits and
> non-deploying validation only, then complete the orchestrator's Canonical
> Merge Gate before executing any host mutation shown below. Even for a
> narrowly scoped host-only run, commit/PR/merge repo changes and refresh local
> `master` plus submodules before applying updates. Treat the commands below as
> deployment examples to run only after that gate.

### 3a. macOS — nixpkgs / nix-darwin

1. Edit `levonk/active/02-config/nix/darwin/flake.nix` input URLs to pin the
   age-approved revisions (e.g. `github:NixOS/nixpkgs/<sha>`), OR run
   `nix flake update` then verify `flake.lock` `lastModified` >= 2 days —
   if fresher, re-pin to the older approved rev.
2. Repeat for `shared/active/02-config/nix/darwin/flake.nix` if it declares
   the same inputs (it is the shared module library — check whether inputs
   live only in the client flake).
3. `cd levonk/active/02-config/nix/darwin && nix flake lock` (or `nix flake update`
   with `--override-input` for the approved revs) to regenerate `flake.lock`.
4. Deploy to each macOS host: sync the updated flake (git pull on host if
   the flake is cloned there, or re-run `configure-macos-host.yml` which
   handles nix-darwin activation), then `darwin-rebuild switch`.
   - `homebrew.onActivation.upgrade = true` means brew formulae/casks
     upgrade during the same activation — this is where brew updates land.
   - If the user chose to hold brew updates, do NOT run activation this run;
     apply nix-only changes via `darwin-rebuild build` + manual switch, or
     defer the whole macOS update.
5. Watch for the known failure modes in
   `nix-darwin-local-validation.md` (unfree packages, Homebrew service
   reload non-zero exits, packages not on PATH after switch).

### 3b. Linux — distro packages

Preferred: dry-run first, then apply.

```bash
# Preview
devbox run -- ansible cloud_servers -m shell -a "apt-get -s upgrade" \
  --vault-password-file ~/.ansible/vault_password

# Apply (Debian/Ubuntu)
devbox run -- ansible cloud_servers -m shell -a \
  "DEBIAN_FRONTEND=noninteractive apt-get upgrade -y" \
  --vault-password-file ~/.ansible/vault_password

# Apply (RHEL-family)
devbox run -- ansible cloud_servers -m shell -a "dnf upgrade -y" \
  --vault-password-file ~/.ansible/vault_password
```

**Kernel updates require a reboot** — schedule/confirm with the user; do
not reboot production hosts automatically. `unattended-upgrades` already
covers security updates continuously; this phase is for the remainder.

### 3c. Windows — winget

```bash
devbox run -- ansible windows_docker_hosts -m win_shell -a \
  "winget upgrade --all --silent --accept-package-agreements --accept-source-agreements" \
  --vault-password-file ~/.ansible/vault_password
```

Skip packages flagged too-fresh if the user asked for strict age gating.
Windows Update cumulative updates: list pending updates and ask the user —
reboot-required, do not auto-install.

### 3d. devbox projects

For each project: `devbox update`, review the `devbox.lock` diff, commit.

### 3e. Ansible-managed host software

After the canonical merge gate (pin bumps must already be merged — inventory
edits are repo changes, not host mutations):

```bash
# Re-run the desktop-apps lane for winget/script/exe installer entries
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/bootstrap-windows-docker-host.yml \
  --vault-password-file ~/.ansible/vault_password \
  --tags desktop-apps
```

Notes per type:

- **winget pins**: `--tags desktop-apps` reinstalls at the new pin. For unpinned
  winget apps, the winget lane (3c) already upgraded them.
- **exe_installer**: presence-gated by exe path — upgrading requires removing
  the old exe first or a vendor upgrade path. Do NOT mass-uninstall without
  user confirmation; report and plan per app.
- **script_installer** (devin-cli, pi): presence-gated by `verify_command`.
  To upgrade, prefer the vendor's own updater when one exists (e.g. devin
  cli's built-in update mechanism); otherwise re-run the installer script on
  the host over SSH — it fetches latest by design. Never disable the presence
  gate in the shared template to force reinstalls.
- **Role-default pins** (orca desktop on Linux, sunshine): redeploy the owning
  playbook per its documentation.

## Phase 4: Verify

Per OS:

- **macOS**: `darwin-rebuild status` shows new generation active;
  `brew outdated` returns empty (or only held-back items);
  `system_profiler SPInstallHistoryDataType` sanity; confirm
  `/run/current-system/sw/bin` tools work (`command -v treehouse herdr`).
- **Linux**: services healthy — `systemctl --failed` empty;
  `docker ps` unchanged (containers are update-all's job);
  `ansible cloud_servers -m ping`.
- **Windows**: `winget upgrade` returns nothing pending;
  Docker Desktop still running (`docker version` via named pipe).
- **All**: re-run the Phase 2 audit commands — "up to date" or
  "held back (<2d / unverifiable)" for everything remaining.

## Phase 5: Canonical Git State and Post-Update Tags

Most git promotion must already have happened **before** applying host updates:
lockfile/config changes are committed, PR'd, merged, and synchronized through
the Canonical Merge Gate in `infrahub-fleet-update.md`. If uncommitted repo
changes remain at this point, the deployment sequence was violated — stop and
reconcile them instead of treating post-deployment commit as normal.

After verification:

1. Confirm the parent and client submodules are clean and at merged `master`
   plus the parent-recorded gitlinks.
2. Create post-update tags (`host-update-post` or the orchestrator's
   `fleet-update-post`) in both repos.
3. Push tags if that is the repository's normal practice.
4. Re-run `git status` — trees must remain clean.

## Phase 6: Report and Handoff

Produce an audit report covering:

- Per host × manager: what was updated (old → new), what was held back and why
- Age-filter violations accepted (brew/winget/apt items with no date data)
- Items needing follow-up: <2d releases to retry next run, local builds,
  kernel updates pending reboot, Windows Update pending
- Rollback tag names for both repos

If pre-existing issues surfaced (failed services, broken hosts), capture a
handoff via the `handoff` skill per `infrahub-update-all.md` Phase 6.

## Quick Reference

```bash
# macOS nixpkgs: newest nixpkgs-unstable commit >=2 days old
CUTOFF=$(date -u -v-2d +%Y-%m-%dT%H:%M:%SZ)
curl -s "https://api.github.com/repos/NixOS/nixpkgs/commits?sha=nixpkgs-unstable&until=$CUTOFF&per_page=1" | jq -r '.[0].sha'

# flake.lock freshness per input
python3 -c "import json; [print(k,v['lastModified']) for k,v in json.load(open('flake.lock'))['nodes'].items() if 'lastModified' in v]"

# brew outdated (arm64 / x86)
ssh auser@<mac> "/opt/homebrew/bin/brew outdated --json=v2"   # or /usr/local/bin/brew

# linux preview / apply
devbox run -- ansible cloud_servers -m shell -a "apt-get -s upgrade"
devbox run -- ansible cloud_servers -m shell -a "DEBIAN_FRONTEND=noninteractive apt-get upgrade -y"

# windows
devbox run -- ansible windows_docker_hosts -m win_shell -a "winget upgrade --all --silent --accept-package-agreements --accept-source-agreements"
```
