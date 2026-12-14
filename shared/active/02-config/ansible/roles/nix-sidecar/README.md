# nix-sidecar

Deploys the shared Nix store sidecar on the Windows Docker host (`nl` region).
The sidecar owns the shared container `/nix` store and runs scheduled Nix
maintenance plus vulnerability scans.

## Behavior

- **Active scan**: daily at 06:15 UTC; scans the active system closure when
  present plus active Nix profiles.
- **Deep scan**: weekly on Sunday at 07:15 UTC; scans all live garbage-collection
  roots, including dormant generations.
- Reports are written as JSON/log/meta triples under
  `/var/lib/nix-vulnix/reports` with `latest-active-*` and `latest-deep-*`
  symlinks.
- The report/state tree lives in the dedicated Docker volume
  `localnet-base-nix-vulnix-reports-volume`, separate from the Nix store,
  config, and cache volumes.
- CVE findings do **not** make the sidecar unhealthy. Scan failure or a stale
  active-scan report does.

## Image workflow

Build on the control machine, push to the registry, then deploy. Do not build
on the Windows target:

```bash
devbox run -- scripts/build-and-push-images.sh localnet-base-nix-sidecar
```

## Deployment

```bash
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/deploy-nix-sidecar.yml \
  --vault-password-file ~/.ansible/vault_password
```

## Monitoring

This service has no HTTP endpoint or Prometheus metrics port. Its scanner
pushes batch health metrics to the monitoring stack's Prometheus Pushgateway
using instance `<inventory_hostname>-nix-sidecar` and mode `active` or `deep`.
The deployment role copies the current scanner script into the recreated
container, passes the Pushgateway configuration as container environment, and
seeds missing dead-man metric groups without overwriting real scan state.

Prometheus evaluates those pushed metrics with the shared vulnix rules:
active scans stale after 30 hours, deep scans after 8 days, scanner failure
`scan_success=0`, degradation `scan_degraded=1`, and an informational fresh
scan-to-scan affected-derivation jump over 100. Container health remains a
separate local service-liveness signal; scan artifacts in the dedicated report
volume remain the durable diagnostic evidence.
