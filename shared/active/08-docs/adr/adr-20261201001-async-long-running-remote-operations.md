# ADR-20261201001: Async Execution for Long-Running Remote Operations

## Status

**Accepted** - 2026-12-01

First applied to the nix-darwin apply task in
`shared/active/02-config/ansible/playbooks/configure-macos-host.yml`.
Rollout to other playbooks is incremental: any task meeting the criteria
below adopts the pattern as it is touched or newly written.

## Context

Ansible tasks run over SSH in the foreground by default: the remote process
is a child of the SSH session, and its lifetime is bound to the control-side
`ansible-playbook` process. This creates a systemic fragility for
long-running operations:

1. **Control-plane death kills target-side work.** If the control machine
   sleeps, the operator session restarts, or the network drops, the SSH
   connection dies and the remote process tree is terminated — even though
   the target itself is healthy and the work was progressing fine.
2. **Progress is not always resumable.** Nix derivations are all-or-nothing:
   a multi-hour compile killed at 90% completion leaves nothing reusable.
   On slow hardware (e.g., an Intel Macmini5,1 compiling source-only Rust
   packages), a single disconnect can cost many hours.
3. **The failure mode appeared in production.** During the baliks-mac-mini
   onboarding (2026-11-30/12-01), a control-side session restart killed an
   in-flight nix-darwin apply after hours of compilation. All compile
   progress was lost and the build restarted from scratch.

Ansible has a built-in mechanism designed exactly for this: `async`/`poll`.
When a task declares `async`, the module runs under `async_wrapper` on the
target, which daemonizes — the remote job is reparented to init and survives
SSH disconnection. The control side polls a job file for completion. If the
control plane dies mid-poll, the target-side job runs to completion
regardless; re-running the playbook converges on the results (for nix, all
completed derivations are already in the store, so the re-run is fast).

### Why there are no disadvantages

- **Same output, same failure semantics.** Polled async results expose the
  same `rc`/`stdout`/`stderr`/`changed` fields as foreground execution;
  `failed_when`/`changed_when`/`register` behave identically.
- **No new dependencies.** `async`/`poll` are ansible-core features; nothing
  is installed on control or target.
- **Negligible cost.** Polling adds one SSH round-trip per interval (60s) —
  irrelevant next to task runtimes measured in minutes or hours.
- **Timeout is a ceiling, not a deadline.** The `async` value only caps
  pathological runaways; setting it generously costs nothing.

## Decision

**All long-running remote operations in Ansible playbooks MUST use
`async`/`poll`.**

### Criteria

A task qualifies as long-running when any of these holds:

- Realistic runtime can exceed **5 minutes** (compiles, image builds/pulls,
  large substitutions, model downloads, backups, sync jobs)
- The operation is **expensive or non-resumable** if interrupted mid-way
- The operation is part of a **deployment/apply** path (as opposed to
  read-only validation)

### Pattern

```yaml
- name: "Long-running operation"
  ansible.builtin.command: ...
  async: "{{ <operation>_async_timeout | default(<generous ceiling>) }}"
  poll: 60
  register: <operation>_result
```

Rules:

1. **`poll` MUST be > 0** (30–60s). `poll: 0` is fire-and-forget: the
   playbook would proceed without knowing the outcome and verification gates
   could not run. Fire-and-forget is only acceptable when a later task
   explicitly collects the job with `async_status` — prefer simple polling.
2. **The timeout MUST be generous** — a ceiling for runaways, sized well
   above the worst realistic runtime, and overridable per host via a
   variable. Slow hardware is a fleet reality (2011-era Macs, armv7 boards).
3. **Verification gates still run.** Tasks following an async operation
   assert real end state (e.g., the nix-darwin generation gate), so a
   tolerated non-zero exit cannot silently pass.
4. **Idempotence is required — and already mandatory.** Re-running after a
   control-plane death must resume or no-op cleanly. This is already a core
   Ansible invariant of the repo; async makes it load-bearing.

### Non-goals

- Short imperative tasks (file copies, service restarts, package installs
  measured in seconds) stay foreground — async there adds noise without
  benefit.
- This ADR does not mandate retroactive rewrites; it governs new tasks and
  any task being modified.

## Consequences

### Positive

- Control-plane interruptions (session restarts, laptop sleep, network
  drops) no longer destroy hours of target-side work.
- Re-running a playbook after an interruption resumes near-instantly for
  nix builds (completed derivations persist in the store) instead of
  restarting from zero.
- Operators can safely detach from long runs without babysitting a terminal.

### Negative / costs

- Slightly more verbose task definitions (two extra lines).
- If the control plane dies, the operator loses streaming output for the
  in-flight job; results are recoverable only by re-running the playbook.
  Acceptable: the alternative is losing the work itself.
- `async` tasks do not support `loop` with `async` in the same way and a few
  action types (e.g., some Windows modules) have caveats — those cases are
  exceptions to be documented when met, not reasons to weaken the standard.

## References

- Incident: baliks-mac-mini onboarding, 2026-11-30/12-01 — multi-hour
  nix-darwin compile lost to control-plane session restart
- Ansible docs: `async`/`poll` task keywords, `async_wrapper` behavior
- First implementation: `configure-macos-host.yml` — "Apply nix-darwin
  configuration" task
