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
- `nix_vulnix_scan_unscanned_paths`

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

## Coverage gaps

vulnix 1.12.x aborts a whole target when the closure root has no loadable
deriver. That is typical of a substituted store path such as the `nix` package
inside a profile: one path used to discard every other package in that target
(`scan_error=partial_target_failures=1/N`).

The flake installs a patched vulnix. The patch skips only the unresolvable
path, emits a `vulnix-coverage-gap` warning, and continues the closure. The
scanner also salvages a target that still dies on this error by scanning the
target's other direct store paths. Either way the gap stays visible:

- `scan_error=partial_path_coverage_gaps=<count>`
- `scan_unscanned_paths` and `scan_unscanned_paths_count` in the `.meta` file
- a sibling `.coverage` file with one `unscanned_path` or `failed_target` line
- `nix_vulnix_scan_degraded=1` and `nix_vulnix_scan_unscanned_paths`

A successful scan with an empty coverage file means every targeted path was
resolved. Do not treat a degraded scan as clean.

## Whitelisting

`whitelist.toml` is Ansible-managed. Do not edit the host file. The role
default `nix_vulnix_whitelist_rules` is an empty list, so nothing is suppressed
until a deployment sets the variable. Override it in that deployment's
inventory group_vars or host_vars. `nix_vulnix_whitelist_content` still appends
raw TOML for rules that do not fit the list.

### Triage workflow

1. Read the latest `.json` report and confirm the finding. The `name` is the
   derivation vulnix matched, and `affected_by` lists the CVE ids.
2. Confirm it is a false positive before whitelisting it. Check the CVE
   description against the actual package. A name collision is a false
   positive; a real vulnerability in that package is not, even when the
   exposure on this fleet is low.
3. Add one rule for the confirmed pair. Use `pname-version` (for example
   `ada-3.4.4`) when only that version was confirmed. Use the bare package
   name when every version collides with the same CVE. Set `cve` so a new CVE
   on the same package still alerts. Put the evidence in `comment` and a
   supporting `issue_url`.
4. Set `until` when the exception is temporary. Leave it unset only for a
   permanent mismatch such as a name collision, and say why in the comment.
5. Redeploy `nix-vulnix`. The next scan omits the whitelisted CVE from the
   primary finding list. Re-open the rule when the package version or the CVE
   description changes.

Example rule:

```yaml
nix_vulnix_whitelist_rules:
  - selector: "ada-3.4.4"
    cve:
      - "CVE-2024-9410"
    comment: "CVE-2024-9410 is Ada.cx, an unrelated web product, not the ada URL parser."
    issue_url: "https://nvd.nist.gov/vuln/detail/CVE-2024-9410"
```

That renders:

```toml
["ada-3.4.4"]
cve = ["CVE-2024-9410"]
comment = "CVE-2024-9410 is Ada.cx, an unrelated web product, not the ada URL parser."
issue_url = "https://nvd.nist.gov/vuln/detail/CVE-2024-9410"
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
profile by building the patched flake under `nix-sidecar/assets/static/nix-sidecar`.
That is the same package the sidecar image bakes in. The build does not modify
the host's default profile, system profile, nix-darwin configuration, or user
profiles. Intel Macs resolve vulnix from the final x86_64-darwin nixpkgs pin
recorded in that flake; every other scanner system uses the 1.12.5 pin.
