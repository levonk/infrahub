# common-firefox-watchdog

Deploys the `memwatch` Firefox runaway-process watchdog to Windows hosts.

## Behavior

- Samples every `firefox_watchdog_sample_interval_minutes` minutes through a repeating SYSTEM scheduled task; each invocation is a one-shot `memwatch sample` run.
- Records every Firefox process's pid, parent pid, inferred profile, private memory, cumulative CPU, per-sample CPU utilization, and system commit charge in rotating JSONL.
- Flags sustained CPU use, large private memory, and rapid memory growth.
- Writes `alerts.json` atomically after each sample for SSH agents and the interactive notifier.
- Runs an interactive-user notifier task on a short cadence that displays Windows toast notifications for newly raised alerts. The task uses a Windows Script Host launcher so the console-subsystem PowerShell process does not flash a window.
- Restricts static executables, configuration, and notifier scripts to read/execute for unprivileged users before registering the SYSTEM task.
- Never kills or restarts Firefox processes.

## Why a host-level Windows task?

memwatch must inspect the native Windows process table, process private commit, system commit charge, and Firefox parent/child command lines. Docker Desktop containers run in an isolated Linux/WSL namespace and cannot see those host processes or display Windows desktop notifications. This is a documented exception to the repository's container-first service rule.

## Binary supply chain

The role expects a GitHub release named `v{{ firefox_watchdog_version }}` in `firefox_watchdog_github_repo` containing `memwatch.exe` and `memwatch.exe.sha256`. The Ansible controller downloads both with the operator's existing `gh` authentication, verifies the SHA256 before transfer, then copies the binary to the Windows host. This supports private release repositories without putting a GitHub credential on the managed Windows host.

## Important variables

See `defaults/main.yml`. Thresholds, intervals, paths, task names, notifier enablement, release repository, and release version are all variables.
