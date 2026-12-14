# nix-vulnix

Installs and schedules [vulnix](https://github.com/nix-community/vulnix) on
fleet machines that own a real `/nix` store: macOS/nix-darwin hosts, Linux
hosts with multi-user Nix, and the OCI host.

## Model

Scan execution is deliberately local. Each machine has an independent Nix
store, so a central scanner cannot see that machine's active system closure or
profiles. Ansible centralizes orchestration, configuration, artifact
collection, and monitoring conventions — not scan execution.

The nix-sidecar uses the same scanner script and artifact layout but scans
only the shared container store in its own report volume.

## Scan modes

- **active**: daily; scans the active system closure when present plus active
  system, root, and per-user Nix profiles.
- **deep**: weekly; scans all live garbage-collection roots, including dormant
  generations. This is broader and noisier, so it runs less frequently.

CVE findings do **not** make the scanner fail. The wrapper returns success
whenever vulnix completed and emitted parseable JSON, including when
vulnerabilities were found. Scanner/runtime failure or invalid output fails
the systemd unit/launchd job.

## Artifacts

All hosts use the shared layout:

```text
/var/lib/nix-vulnix/
├── bin/nix-vulnix-scan.sh
├── cache/                  # vulnix NVD cache + XDG cache
├── logs/                   # scheduler operational logs
├── reports/
│   ├── scan_<timestamp>_active.json
│   ├── scan_<timestamp>_active.log
│   ├── scan_<timestamp>_active.meta
│   ├── latest-active.json -> ...
│   ├── latest-active.log -> ...
│   └── latest-active.meta -> ...
└── whitelist.toml
```

`deploy-nix-vulnix.yml` fetches the latest JSON/log/meta triples to the
control machine at `.cache/nix-vulnix-reports/<inventory_hostname>/`. This is
git-ignored operational evidence. The host-local report tree remains the
canonical history.

## Monitoring

The primary health path is the monitoring stack's Prometheus Pushgateway.
After every scan, the wrapper pushes a small batch metric set for its
`inventory_hostname` and scan mode. Ansible also seeds a missing grouping with
`nix_vulnix_scan_last_run_timestamp_seconds=0` without overwriting existing
scan timestamps, so a host whose scheduler never runs is visible to the
dead-man alert instead of being silently absent.

Pushed metrics include:

- `nix_vulnix_scan_expected`
- `nix_vulnix_scan_success`
- `nix_vulnix_scan_degraded`
- `nix_vulnix_scan_last_run_timestamp_seconds`
- `nix_vulnix_scan_duration_seconds`
- `nix_vulnix_scan_affected_derivations`
- `nix_vulnix_scan_affected_derivations_delta`
- `nix_vulnix_scan_targets`
- `nix_vulnix_scan_target_failures`

Prometheus alerts live in `monitoring-prometheus/templates/rules/vulnix.yml.j2`:
active scans are stale after 30 hours, deep scans after 8 days, scanner failure
is `scan_success=0`, and degradation is `scan_degraded=1`. A scan-to-scan
affected-derivation jump over 100 produces an informational Alertmanager-visible
signal only while the scan result is fresh; it is intentionally not per-CVE
noise. Alertmanager inhibits older failure/degradation state when the fresher
root signal is that the scan has gone stale.

On Linux the scanner still writes equivalent node_exporter textfile metrics
when the configured textfile directory exists. That is a host-local
compatibility signal, not the fleet-wide collection path; most scanner hosts do
not run a Prometheus-scraped node_exporter. Metric pushes are best-effort and
never convert an otherwise successful vulnerability scan into a scan failure;
loss of pushes is detected through timestamp staleness.

The systemd service runs with `ProtectSystem=strict`, `ProtectHome=read-only`,
`PrivateTmp`, and `NoNewPrivileges`; only the scan state and textfile metric
directories are writable.

## Whitelisting

`whitelist.toml` is Ansible-managed. Put TOML rules in
`nix_vulnix_whitelist_content`; do not edit the host file manually. Example:

```toml
["patch"]
cve = ["CVE-2018-6952", "CVE-2018-6951"]
until = "2027-01-01"
comment = "temporary accepted exception"
issue_url = "https://example.invalid/issue/123"
```

Rules without an expiry date should be rare and reviewed. Whitelisted findings
are still represented by vulnix metadata when requested, but normal scans keep
them out of the primary finding list.

## Deployment

Pass all three fleet inventories together:

```bash
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/macos-hosts.yml \
  -i levonk/active/02-config/ansible/inventories/localnet.yml \
  -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-nix-vulnix.yml \
  --vault-password-file ~/.ansible/vault_password
```

Run an immediate active scan during deployment only when desired; the first
scan can take several minutes because it initializes the NVD cache:

```bash
-e nix_vulnix_run_initial_scan=true
```

## Package pinning

The role installs vulnix into a dedicated `/nix/var/nix/profiles/vulnix`
profile from the same pinned nixpkgs revision used by the nix-sidecar image.
It does not modify the host's default profile, system profile, nix-darwin
configuration, or user profiles.
