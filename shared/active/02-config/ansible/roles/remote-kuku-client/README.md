# remote-kuku-client

Installs the **experimental** [KuKu Remote](https://github.com/kukuvm/kuku-remote)
client (pre-1.0, pinned — see `remote-kuku-relay` for the pin policy) on the
two x86_64 experiment endpoints and prepares private-relay configuration:

| Endpoint | Platform | Artifact |
|---|---|---|
| `dtop202311` | Windows x64 | `KuKu-Remote-windows-x64.msi` (silent `/qn /norestart`) |
| `lzkmbp2018` | macOS x64 (Intel) | `KuKu-Remote-<ver>-x64.dmg` (hdiutil copy to `/Applications`) |

Both artifacts are verified against the upstream `.sha256` manifests before
installation. **Windows ARM64 has no official upstream artifact** — that
limitation is documented here rather than silently ignored; do not target
Windows-on-ARM hosts with this role.

## What is automated

- Download + sha256 verification of the pinned client artifacts.
- Windows: silent MSI install (pattern copied from `security-wazuh-agent`),
  verified through the uninstall registry.
- macOS: DMG attach → `ditto` copy into `/Applications` → detach → quarantine
  removal, verified through `CFBundleShortVersionString`. Re-installs are
  skipped when the installed version already matches the pin.
- Rendering of the `kuku-relay://v1/...` quick-import code — byte-compatible
  with upstream `build_relay_quick_import_code` (compact JSON, exact key
  order, base64url-no-pad) — into a restricted file on the endpoint
  (`0600`, GUI-user owned on macOS). The code embeds the vault-managed
  access key: all key-bearing tasks are `no_log`, and nothing is written to
  the repository or Ansible output.

## What is NOT automated (manual handoffs)

1. **Relay import (both platforms)**: a human pastes the import-code file
   contents once into KuKu Remote → *Import Relay Code* on each endpoint,
   verifies the route chip shows the self-hosted relay, then deletes the
   file. Upstream documents no headless configuration path for the GUI
   client's relay list.
2. **macOS TCC grants (`lzkmbp2018`)**: a human must enable KuKu Remote
   under System Settings → Privacy & Security → **Screen Recording** and
   → **Accessibility**, then restart the client if prompted. These are
   per-user/per-host SIP-protected TCC grants — they cannot be completed or
   truthfully verified as granted by Ansible, and this role never claims
   otherwise.

## Secrets

The relay access key comes exclusively from `vault_kuku_relay_access_key`
(same value the relay container uses). See `remote-kuku-relay/README.md`
for the exact vault handoff.

## Rollback

1. Windows: uninstall "KuKu Remote" from installed apps (MSI supports clean
   uninstall) or `win_package state: absent` with the same MSI.
2. macOS: remove `/Applications/KuKu Remote.app` and the per-user
   `~/.kuku-remote/` handoff directory.
3. Remove the import-code files on every endpoint (they embed the key).
4. Vault key rotation/deletion is an operator decision after endpoint
   cleanup — never automatic.
