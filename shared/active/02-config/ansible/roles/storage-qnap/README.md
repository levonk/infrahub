# storage-qnap

Configures a QNAP QTS NAS for reliable Tailscale access, hardened SSH/SMB,
reduced service exposure, and optional external-disk plain-file backups.

QTS does not provide a dependable Python interpreter, systemd, or a normal
Linux package manager, so this role intentionally uses `ansible.builtin.raw`
for host operations.

Major managed behaviors include:

- key-only SSH administration with post-quantum-preferred key exchange
- official Tailscale QPKG installation, authentication, and service resilience
- SMB2/SMB3 protocol bounds and NTLMv2/signing/encryption policy
- disabling unused services such as NFS, Squid/c-icap, CloudLink, WebDAV,
  VirtualHere, UPnP, NetBIOS/TCP 139, Qsync, DownloadStation, and Qmiix
- restricting the QTS web administration interface to HTTPS
- locking down the Syncthing administrative GUI bind address
- optional external USB disk backup automation

The role does not create SMB shares or NAS users. Those remain QTS data-plane
configuration and should be managed explicitly before exposing them.

## External disk plain-snapshot backup

### Source of truth

The backup implementation is Ansible-managed. Do not treat the live script on
the QNAP as editable source code.

- script template: `roles/storage-qnap/templates/run-qnap-backup.sh.j2`
- deployment tasks: `roles/storage-qnap/tasks/main.yml`
- generic defaults: `roles/storage-qnap/defaults/main.yml`
- client enablement, disk UUID, scope, schedule, and retention:
  client inventory such as `levonk/.../group_vars/qnap_hosts.yml`
- validation: `playbooks/validate-qnap.yml`

Rules:

1. Never edit `/share/CACHEDEV1_DATA/.backup/qnap-external/bin/run-qnap-backup.sh`
   as the permanent change path. Edit the Ansible template and deploy.
2. Temporary debugging copies are acceptable, but must not become the running
   configuration.
3. Backup behavior changes must go through the normal Ansible branch, commit,
   deployment, and validation workflow.
4. The disk UUID must come from client inventory. Never back up to an
   unidentified external disk merely because it is the only disk currently
   attached.

### What Ansible does and does not do

Ansible rolls out:

- the backup script
- executable permissions and shell syntax validation
- the cron schedule
- source-share validation
- backup automation validation

Ansible intentionally does **not** automatically erase or format an external
disk. Disk erasure is a destructive one-time operational action. It must be
performed manually after positively identifying the exact device model, size,
partition table, and intended filesystem UUID. Do not encode a blind
`mkfs`/partitioning operation in the recurring deployment path.

The initial backup seed may also be started manually as an operational action,
but the script it runs is the Ansible-deployed script. Subsequent execution is
cron-driven.

### Backup format

Backups are plain filesystem snapshots:

```text
<external-mount>/snapshots/YYYYMMDD-HHMMSS/<share-name>/...
<external-mount>/snapshots/latest -> YYYYMMDD-HHMMSS
```

Each completed snapshot is directly browsable and restorable as ordinary
files. There is no compressed container, backup database, proprietary archive,
or required external restore index.

Unchanged files are hard-linked against the prior snapshot. This is space-efficient,
but hardlinks are not independent physical copies: physical disk
 corruption can affect every hardlink to the same data blocks.

ext4 is the preferred filesystem because the backup is Linux/QNAP-hosted and
needs POSIX ownership, permissions, hardlinks, journaling, and large
filesystem support. It is not QNAP-proprietary; the disk can be mounted from a
normal Linux system for recovery.

### Runtime sequence

Every backup run must follow this order:

1. acquire the local job lock
2. logically authorize/attach the configured backup USB device when USB
   lifecycle management is enabled
3. locate the ext4 partition by configured UUID
4. use an existing correct mount or mount the partition
5. validate mount state, free space, required sources, and nonempty sources
6. copy each configured share into a temporary `.inprogress-*` snapshot
7. promote the completed snapshot atomically
8. update the `latest` symlink
9. perform metadata dry-run verification against each source
10. prune snapshots beyond configured retention
11. write machine-readable completion status
12. emit success/failure monitoring signals
13. `sync`
14. unmount the external filesystem
15. logically deauthorize/detach the configured backup USB device
16. only then consider the disk safe to power off

USB deauthorization is logical detachment from the operating system, similar
to unplugging the data connection and then plugging it back in when
reauthorized. It does not guarantee that the USB enclosure removes power from
the drive. The script must not power off a smart plug directly unless a future
locally authenticated, observable power-control integration has been designed
and codified.

QTS may automatically mount a newly authorized USB partition below
`/share/external`. That behavior is expected. The backup run may use that
existing correct mount or mount the partition itself, but completion unmounts
every mount of the identified backup partition before USB deauthorization. The
USB cycle test also removes QTS automatic mounts so the test does not require
manual cleanup; mounts outside that QTS automount path remain a hard refusal.

### Power safety rules

These rules are mandatory:

- Never cut power while the external filesystem is mounted.
- Never treat the smart plug as the backup trigger by itself.
- Never power off merely because a copy appears inactive; check the status or
  mount table.
- Power off only after `power_safe=yes` in `last-status.env` or after
  confirming the external partition is absent from `/proc/mounts`.
- If unmount fails, the disk is not safe to power off.
- If the strip also powers the NAS, it must not be used for this workflow.

Manual status check on the NAS:

```sh
cat /share/CACHEDEV1_DATA/.backup/qnap-external/last-status.env
cat /proc/mounts | grep /dev/sd
```

### Scope and retention

The current design is user-data-only backup. It intentionally excludes
Container Station application state because live container databases/volumes
need consistency-aware handling.

Client inventory controls:

```yaml
storage_qnap_backup_enabled
storage_qnap_backup_partition_uuid
storage_qnap_backup_sources
storage_qnap_backup_exclude_patterns
storage_qnap_backup_snapshot_retention
storage_qnap_backup_schedule
```

Retention is currently count-based: keep the newest configured number of
complete snapshots. More complex daily/weekly/monthly retention must be
implemented explicitly rather than improvised.

### Monitoring and alerting

The script writes:

- detailed log: `/share/CACHEDEV1_DATA/.backup/qnap-external/backup.log`
- prior log: `/share/CACHEDEV1_DATA/.backup/qnap-external/backup.previous.log`
- machine status: `/share/CACHEDEV1_DATA/.backup/qnap-external/last-status.env`
- success timestamp: `/share/CACHEDEV1_DATA/.backup/qnap-external/last-success`
- failure timestamp: `/share/CACHEDEV1_DATA/.backup/qnap-external/last-failure`

Failures are also written to the QTS event log using `log_tool`, which allows
QTS Notification Center rules to forward them if the user has configured
email/push notification delivery.

Optional external hooks:

```yaml
storage_qnap_backup_healthchecks_ping_url: ""
storage_qnap_backup_ntfy_url: ""
```

A Healthchecks-style dead-man monitor is required: the absence of an expected
success signal must itself alert. Without it, a dead NAS, broken cron service,
or completely missed schedule can remain silent. The script emits three ping
types when `storage_qnap_backup_healthchecks_ping_url` is configured:

- `/start` when a run begins (enables duration measurement and hung-run detection)
- the bare URL on success
- `/fail` on failure (immediate alert instead of waiting for the grace window)

When `storage_qnap_backup_ntfy_url` is configured, the script also pushes:

- a high-priority failure notification on failure
- a low-priority completion notification on success — this is the operator's
  signal that the disk is unmounted and the smart plug may be powered off

Both URLs are capability URLs (possession allows use), so the real values must
live in the client vault (`vault_qnap_backup_healthchecks_ping_url`,
`vault_qnap_backup_ntfy_url`), never in plaintext inventory or `shared/`.
Validation fails while the endpoints are unconfigured, because monitoring is a
mandatory part of the backup deliverable.

### Deployment and validation

From the client submodule:

```sh
cd levonk
just levonk-deploy-qnap
just levonk-validate-qnap
```

The validation playbook checks that the script is installed, executable,
shell-syntax-valid, scheduled in cron, and that required source shares exist.
It also reads `last-status.env` and fails when the latest backup did not
complete successfully within the last 36 hours, the disk is not power-safe, or
USB lifecycle management did not leave the backup disk logically detached.

QTS ships rsync 3.0.7, which can emit a spurious
`rsync error: syntax or usage error (code 1)` after an otherwise successful
dry-run comparison that finds differences. The backup script therefore uses
`--stats` during verification and accepts that specific exit only when the
`(DRY RUN)` completion marker proves that rsync finished the comparison.

### Manual operational commands

Run one backup immediately:

```sh
/share/CACHEDEV1_DATA/.backup/qnap-external/bin/run-qnap-backup.sh
```

Monitor progress:

```sh
tail -f /share/CACHEDEV1_DATA/.backup/qnap-external/backup.log
```

Inspect status:

```sh
cat /share/CACHEDEV1_DATA/.backup/qnap-external/last-status.env
/share/CACHEDEV1_DATA/.backup/qnap-external/bin/qnap-backup-usb.sh status
```

Test the logical USB attach/detach cycle without copying backup data. The
test refuses to run while a backup is active or while the backup filesystem is
mounted outside QTS's `/share/external` automount path. It unmounts QTS
automounts before detaching and leaves the device logically detached:

```sh
/share/CACHEDEV1_DATA/.backup/qnap-external/bin/qnap-backup-usb.sh cycle-test
```

### Restore rules

Restore tests must use scratch locations and must never overwrite production
data. Because snapshots are plain trees, file restore can be ordinary `cp` or
`rsync` after mounting the external disk read-only where practical.

A quarterly or otherwise cadence-driven restore test should verify usability,
not merely file existence: open representative files, compare hashes for a
sample, and record whether recovery objectives were met.
