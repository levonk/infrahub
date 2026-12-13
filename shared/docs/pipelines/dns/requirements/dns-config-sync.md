# DNS configuration and artifact synchronization

## Status

Implemented for the Linux full-chain DNS deployment. Windows Docker Desktop
remains excluded from client-facing DNS. The Raspberry Pi `dns-lite` chain is
intentionally not part of the full-chain hash because it is a reduced-capability
chain with different rendered configuration.

## Control plane vs data plane

Git, inventory, and Ansible vault are the source of truth. Running containers,
Docker volumes, and the AdGuard UI are not authoritative.

Each Linux full-chain deployment now renders the effective configuration on the
target host before containers start. Files retain their historical `.template`
names because container entrypoints already mount those paths, but operational
`{DNS_*}`/`{PROXY_*}` and Ansible `{{ dns_* }}` placeholders have already been
resolved. Container entrypoints detect this host-rendered state and copy the
files verbatim; legacy runtime substitution remains only as a compatibility
path for the deprecated Windows volume-seeding flow.

## Canonical publisher and controller cache

One full-chain node is the canonical synchronization publisher. The default
selection is deterministic:

1. first host in the optional `dns_full_chain_hosts` inventory group
2. otherwise first host in `cloud_servers`
3. otherwise first host in `localnet_hosts`

Set `dns_config_sync_primary_host` explicitly in client inventory when these
groups are deployed in separate Ansible runs or when a different Linux node
should be canonical.

The publisher writes synchronization references to the Ansible controller cache,
by default:

```text
~/.cache/infrahub/dns-config-sync/
├── rendered-config.sha256
├── rendered-config-manifest.yml
├── blocklist.cdb
└── blocklist-manifest.yml
```

This cache is a distribution mechanism, not a second source of truth. It may be
deleted and rebuilt by deploying the canonical publisher again.

## Rendered configuration convergence

`roles/dns/tasks/render-configs.yml` renders:

- CoreDNS `Corefile.template`
- dnscrypt-proxy tier configuration templates
- Unbound validator/Tor/root configuration templates
- dnsdist `dnsdist.conf.template` and `query.acl.template`
- AdGuard `seed/AdGuardHome.yaml`

Static non-template configuration files are copied through the explicit
`dns_static_mount_files` list. Raw template trees are deliberately not copied
over the live mount directory because doing so would erase the rendered output
on every deployment and make change detection meaningless.

When adding a new rendered or static DNS configuration file, add it to
`dns_rendered_template_files` or `dns_static_mount_files` in
`roles/dns/defaults/main.yml`. Otherwise it will not be deployed, hashed, or
drift-validated.

The rendered-config hash covers every file in the CoreDNS, dnscrypt-proxy,
Unbound, and dnsdist template mount directories plus the declarative AdGuard
seed configuration. That non-secret hash is also injected as
`DNS_CONFIG_SYNC_SHA256` into config-consuming containers. When the rendered
configuration changes, `community.docker.docker_container` detects the changed
environment and recreates each container through the normal deployment and
health-check path; there is no separate unverified post-deploy restart step.
Similarly, dnsdist receives `DNS_BLOCKLIST_ARTIFACT_SHA256` so a changed exact
blocklist artifact recreates dnsdist through its normal health-checked path.

For secrets, optional dnsdist control/web values are pre-hashed rather than
plaintext, and the rendered dnsdist config is mode `0600`. The AdGuard admin
password remains a bcrypt hash and the host seed file is also mode `0600`.

## Declarative AdGuard convergence

The desired `AdGuardHome.yaml` is rendered on every deployment. Deployment
stops the existing AdGuard container only when it is already running, copies
the exact desired file into `localnet-dns-adguard-conf-volume`, removes the
temporary seed container, and starts AdGuard again.

Manual edits made through the AdGuard UI are therefore operational-only and are
reverted by the next deployment. If a UI change is intended to persist, move it
into the Ansible template/inventory/vault first.

## Exact blocklist artifact distribution

`blocklist.cdb` is a generated artifact, not desired-state configuration. The
canonical publisher compiles it once during deployment and publishes the exact
bytes plus a manifest to the controller cache. Replica nodes copy those exact
bytes; they do not independently download and compile potentially different
live blocklist content.

When the canonical publisher is in the same Ansible play, task ordering causes
it to compile and publish before replicas copy the artifact. If the canonical
artifact is unavailable and a replica already has an artifact, the replica keeps
that last-known artifact as the FR-034 availability fallback. If the replica has
no artifact and the canonical publisher is not part of the play, a local
bootstrap compile is allowed so the first deployment does not deadlock. A
bootstrap-compiled artifact is node-local and is not published as canonical.

Linux dnsdist bind-mounts:

```text
{{ localnet_services_dir }}/dns/blocklists/compiled/blocklist.cdb
```

through the parent directory as `/etc/dnsdist/blocklists:ro`. The former
`localnet-dns-blocklist-cdbs-volume` is not part of the Linux runtime path.

## Drift validation

`validate-dns.yml` now performs config-sync validation before the existing
behavioral checks. For each targeted full-chain Linux node it verifies:

- the rendered-config hash can be calculated
- no unresolved operational placeholders remain
- the controller canonical rendered-config reference exists
- the target rendered-config hash matches the canonical hash
- the controller canonical blocklist artifact exists
- the target has a blocklist artifact
- the target blocklist checksum matches the canonical artifact checksum

Validation prints the actual target hashes and fails with the list of failed
checks. It is read-only with respect to DNS hosts.

The existing behavioral validation remains necessary. Hash equality proves that
nodes received the same desired inputs; it does not prove that containers are
running, ports are bound correctly, or DNS answers are correct.

## Operational procedure

1. Make DNS changes in Git, inventory, or vault.
2. Deploy the canonical full-chain publisher first, or deploy all full-chain
   Linux nodes in one play so the publisher can produce the canonical artifact
   before replicas copy it.
3. Deploy remaining full-chain Linux nodes.
4. Run `validate-dns.yml`.
5. Treat drift failures as convergence problems: redeploy the canonical node or
   investigate manual/host-specific mutation before changing behavior.

`dns-lite` deployments remain separately templated and are not expected to match
the full-chain rendered hash. A future enhancement can define a shared policy
model and a separate `dns-lite` canonical hash, but the Pi must not be treated
as a full-chain node merely because some inputs are shared.
