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

On Linux the scanner writes Prometheus textfile metrics when the configured
node_exporter textfile directory exists:

- `nix_vulnix_scan_success{mode=...}`
- `nix_vulnix_scan_last_run_timestamp_seconds{mode=...}`
- `nix_vulnix_scan_affected_derivations{mode=...}`

Alert on scan failure or staleness, not on the mere presence of CVEs. The
affected-derivation count is useful context in an alert or dashboard but is
not itself a scanner health signal. On macOS the same metrics are written if a
compatible textfile directory is configured; otherwise the launchd job state
and report metadata remain the health evidence.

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
