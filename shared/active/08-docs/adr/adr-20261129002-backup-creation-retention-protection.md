---
modeline: "vim: set ft=markdown:"
title: "ADR: Backup Creation, Retention, Protection, and Restore Verification"
adr-id: "20261129002"
slug: "backup-creation-retention-protection"
url: "https://github.com/levonk/infrahub/blob/master/shared/active/08-docs/adr/adr-20261129002-backup-creation-retention-protection.md"
synopsis: "Treat backup creation as a first-class security control with consistent inventory, consistent data protection, immutable copies, monitoring, retention tiers, and scheduled restore verification."
author: "https://github.com/levonk"
date-created: "2026-11-29"
date-updated: "2026-11-29"
date-review: "2027-05-29"
date-triggers: ["2026-11-29"]
version: "0.1.0"
status: "proposed"
aliases: []
tags: [doc/architecture/adr, backup, recovery, security, retention, immutability]
supersedes: []
superseded-by: []
related-to:
  - "adr-20261129001-exposure-risk-framework"
  - "adr-20260624001-hybrid-sensitive-information-storage"
  - "adr-20260822001-volume-ownership-init-pattern"
scope:
  impact-scope: [backup, recovery, service-catalog, volumes, databases, vault, saas-inventory, monitoring]
  excluded-scope: [incident-response-procedure, detailed-vendor-selection]
  client-scope: [all]
---

# Decision Record: Backup Creation, Retention, Protection, and Restore Verification

- belongs in `shared/active/08-docs/adr/adr-*.md`

---

## Context

Infrahub documentation already recognizes that stateful services need backup verification, and individual ADRs contain examples of volume backup/restore commands. However, there is no fleet-wide decision that makes **backup creation** a required deliverable for stateful services.

Copying a live container volume is not always a valid backup. Databases often require logical dumps or coordinated snapshots. Backup failure can be silent unless monitored. Backups frequently contain credentials, tokens, personal data, and application state equivalent to secrets. Losing the backup encryption key can make otherwise healthy backups useless. Conversely, compromise of backup infrastructure can expose or destroy every protected system.

Restore verification remains necessary, but it is downstream of a more basic requirement: the backup must actually be created, protected, monitored, retained, and attributable to a service recovery objective.

## Constraints

- No plaintext secrets may appear in backup metadata, scripts, logs, reports, or `shared/`.
- Backup credentials must be separate from normal service credentials where practical.
- Backup configuration must follow the shared/client split.
- Backup jobs must be observable; silent backup failure is treated as a security issue.
- Backup systems are critical control planes under the exposure risk framework.
- Database backups must use consistency-aware methods appropriate to the database.
- Backup verification must not overwrite production data.

## Decision

Adopt backup creation, retention, protection, monitoring, and restore verification as mandatory design inputs for every stateful service.

### Backup scope classes

Services must declare whether they create or depend on any of the following backup classes:

- `logical_database_dump` — database-native export before or alongside volume backup
- `volume_snapshot` — filesystem/container-volume copy after consistency requirements are met
- `configuration_export` — declarative or generated configuration export
- `secret_store_backup` — encrypted vault or secret-store backup
- `saas_export` — export of cloud/SaaS control-plane or user data where supported
- `none_stateless` — no persistent data requiring backup
- `none_accepted_loss` — persistent data exists but loss is explicitly accepted

`none_accepted_loss` requires a written reason and review date. It must not be used merely because backup was not implemented.

### Required metadata

Stateful service metadata should support:

```yaml
backup:
  required: true
  classes: [logical_database_dump, volume_snapshot]
  schedule: daily
  retention:
    daily: 14
    weekly: 8
    monthly: 12
  rpo: 24h
  rto: 8h
  encryption: required
  immutable_copy: required
  offsystem_copy: required
  monitoring: required
  restore_test_cadence: quarterly
  backup_owner: infrahub
  notes_ref: internal-docs/research/service/example/backup.md
```

Exact key placement may evolve during implementation, but the information content is required.

### Protection requirements

1. Backups containing `private`, `sensitive`, or `secrets` data must be encrypted at rest and in transit.
2. Backup encryption keys must be backed up independently and must not be stored only inside the backup they protect.
3. Backup credentials should have least privilege and should not be able to alter production data merely because they can write backups.
4. At least one offline, immutable, off-system, or independently controlled copy is required for critical services.
5. Backup infrastructure must be treated as a control-plane system with high or critical priority.
6. Backup repositories must not be broadly network-exposed merely for convenience.

### Creation monitoring

Backup completion must emit a machine-checkable success signal. Monitoring must detect:

- missed backup schedule
- incomplete backup
- failed consistency check
- abnormal size change
- encryption/key-access failure
- destination unavailable or full
- retention pruning failure

A dead-man alert is required for critical backup jobs: absence of the expected success signal is itself an alert.

### Restore verification

Restore verification must test usability, not merely file existence. Depending on service criticality, verification may include:

- decrypting and listing an archive
- restoring a database dump into a scratch database
- running application-specific integrity checks
- booting a scratch service against restored data
- validating configuration references and ownership
- recording restoration time against the service RTO

Restore tests must use isolated scratch resources and must never overwrite production data.

### Pre-deployment backups

Before deployments that mutate stateful service data or major versions, the deployment workflow must confirm that the required backup is current or explicitly record the owner's acceptance of the additional risk.

## Consequences

### Positive

- Backup becomes an intentional security and resilience control rather than an afterthought.
- Backup failure becomes observable.
- Database consistency is represented explicitly.
- Backup systems receive appropriate control-plane priority.
- Restore tests can be measured against RPO/RTO rather than performed ad hoc.

### Negative

- More metadata and backup jobs must be maintained.
- Immutable/off-system backup copies add cost and operational complexity.
- Logical database dumps require service-specific implementation work.

### Risks

- Backup repositories centralize sensitive data and become high-value targets.
- Encryption-key loss can make backups unusable.
- Restore tests can leak data if scratch environments are not isolated.

## Implementation outline

1. Add backup metadata to the service schema in the exposure risk framework.
2. Inventory current stateful services and classify them.
3. Identify services with no backup creation coverage.
4. Prioritize backup creation for authentication, vault/secrets, databases, user-data services, and cloud control-plane exports.
5. Add project-lint validation for missing backup metadata.
6. Implement monitoring and dead-man alerts before expanding to lower-criticality services.
7. Schedule restore verification by service criticality.
