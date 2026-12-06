# storage-qnap

Configures a QNAP QTS NAS for reliable Tailscale access and SMB3 file sharing.

QTS does not provide a dependable Python interpreter, systemd, or a normal Linux
package manager, so this role intentionally uses `ansible.builtin.raw` for all
host operations. It hardens QTS SSH for key-only admin authentication with
post-quantum-preferred key exchange, installs/upgrades the official Tailscale
QPKG with SHA256 verification, enables the QPKG service, performs non-interactive Tailscale
authentication with an auth key, disables Tailscale DNS/route mutation by
default, enforces SMB2/SMB3 protocol bounds and NTLMv2/signing/encryption
policy, disables NFS when
`storage_qnap_nfs_enabled` is false, disables the ProxyServer Squid/c-icap
stack when `storage_qnap_proxyserver_enabled` is false, and disables
CloudLink/myQNAPcloud tunneling when `storage_qnap_cloudlink_enabled` is false, and disables WebDAV/VirtualHere when their respective enable variables are false, and locks the Syncthing administrative GUI to a non-wildcard bind address when `storage_qnap_syncthing_gui_lockdown_enabled` is true, and disables UPnP discovery/port-forwarding when `storage_qnap_upnp_enabled` is false, and disables legacy NetBIOS/TCP 139 exposure when `storage_qnap_netbios_enabled` is false. It can also disable
the Qmiix cloud/local workflow automation agent when `storage_qnap_qmiixagent_enabled`
is false.
is false. When enabled by client inventory, it can also install a daily rsync/hardlink
plain-file snapshot backup to a client-identified external ext4 disk. Snapshots
are ordinary browsable filesystem trees rather than compressed or database-backed
backup repositories; runtime status is logged on the NAS and failures are emitted
to the QTS event log, with optional healthchecks/ntfy webhook integration.

The role does not create SMB shares or NAS users. Those remain QTS data-plane
configuration and should be managed explicitly before exposing them.
