# Windows Docker Desktop Port-53 DNS Constraint

**Date:** 2026-12-11
**Status:** Confirmed deployment constraint — Windows Docker Desktop is excluded from client-facing DNS service
**Related:** `cross-cluster-dns-failover.md`, `../complete-dns-chain.md`, `dns-testing-strategy.md`

## Decision

Windows Docker Desktop hosts **must not be relied on as LAN or tailnet DNS
servers on port 53**. Client-facing DNS must run on Linux hosts with real
Linux networking semantics (Raspberry Pi, Linux servers, Proxmox VMs, or cloud
Linux hosts). Windows machines may consume that DNS, and Windows Docker may
run unrelated containers, but Windows Docker Desktop is not a supported data
plane for critical DNS service.

This is not a claim that port 53 can never bind on any Windows/Docker Desktop
version. It can work in some versions and configurations. The correct planning
conclusion is narrower and stronger: **it is not a reliable or supportable
substrate for production DNS**.

## Public evidence

### 1. Docker Desktop is a VM plus userland forwarding, not native host networking

Docker's current networking documentation states that Docker Desktop runs the
Docker Engine inside a lightweight Linux VM. On Windows, `com.docker.backend.exe`
translates traffic between the Windows host and that VM. Published ports are
listened to by the Docker Desktop backend and forwarded into the VM.

Source: [Docker Desktop networking](https://docs.docker.com/desktop/features/networking/)

Consequence: `-p 53:53/udp` on Windows is not equivalent to a Linux host
directly binding a DNS daemon to the LAN interface. It depends on Docker
Desktop's proxy/control-plane path remaining compatible with a critical,
low-level infrastructure port.

### 2. Windows networking itself can claim port 53 through ICS/HNS/WSL

Public Docker and Microsoft/WSL issue reports show Windows' Internet
Connection Sharing service (`SharedAccess`) listening on `0.0.0.0:53` when
WSL/Hyper-V networking is active. Attempting to stop or disable it is not a
valid production workaround because Host Network Service (HNS)/ICS are part of
the Windows virtual networking dependency chain; disabling them can prevent
WSL/Docker networking from working and has been associated with system
instability in user reports.

Sources:

- [docker/for-win#10601 — port 53 already in use; PID belongs to SharedAccess](https://github.com/docker/for-win/issues/10601)
- [microsoft/WSL#6646 — ICS cannot be disabled; port 53 conflict](https://github.com/microsoft/WSL/issues/6646)
- [Pi-hole Userspace — Docker unable to bind to port 53](https://discourse.pi-hole.net/t/docker-unable-to-bind-to-port-53/45082)

Important detail from the Microsoft/WSL thread: later reporters state that
this can reproduce without Docker installed simply by starting WSL2. That means
"upgrade/downgrade Docker" is not a complete explanation or fix.

### 3. A host-side DNS listener can break Windows virtual networking, not just fail to start

In [docker/for-win#5085](https://github.com/docker/for-win/issues/5085), a
Docker engineer described the underlying collision plainly: HNS does not want
another process listening on port 53 on any interface, while Docker/HNS also
needs DNS functionality for container networking. That matches the operational
symptom that this is not merely "the DNS container cannot start"; depending on
bind ordering and Windows/Docker state, WSL/HNS/Docker startup itself can fail
or misbehave.

This is the key reason service-order workarounds are unacceptable. Winning the
race for port 53 can turn the DNS container into the thing that breaks Windows
virtual networking.

Scope note: that 2019 report primarily involved Windows-container networking.
Linux-container deployments use a different Docker Desktop path, but the WSL2,
HNS, ICS, and port-forwarding layers still overlap. The report is cited here as
evidence of platform-level fragility around port 53, not as proof that every
Linux-container failure has the same root cause.

### 4. Docker Desktop has already regressed UDP port 53 once

Docker Desktop 4.35.0/4.35.1 broke UDP port-53 publishing for AdGuard Home,
Pi-hole, CoreDNS, and similar containers. Docker fixed that specific regression
in 4.36.0.

Sources:

- [docker/for-win#14384 — cannot bind port 53/udp on Docker Desktop 4.35.0](https://github.com/docker/for-win/issues/14384)
- [docker/for-win#14399 — binding UDP port 53 not working](https://github.com/docker/for-win/issues/14399)
- [Docker Desktop release notes — 4.36.0 fixed UDP port 53 binding on Windows](https://docs.docker.com/desktop/release-notes/)

This proves that "it worked before" is not evidence of a stable interface. DNS
is infrastructure; depending on version-specific Docker Desktop port-forwarding
behavior creates an avoidable update/reboot failure mode.

### 5. The direct-attachment alternatives are unavailable or limited

Docker documents that macvlan networking only works on Linux hosts and is not
supported on Docker Desktop for Windows.

Source: [Docker macvlan driver platform support](https://docs.docker.com/engine/network/drivers/macvlan/)

Docker Desktop 4.34+ has an opt-in host-networking feature, but Docker's own
limitations state that containers cannot bind to host interface IP addresses,
the feature operates only at layer 4 (TCP/UDP), lower-layer protocols are not
supported, Enhanced Container Isolation is incompatible, and only Linux
containers are supported.

Source: [Docker host network driver — Docker Desktop limitations](https://docs.docker.com/engine/network/drivers/host/)

Therefore Windows Docker Desktop still does not provide the Linux-style host
or macvlan network attachment model expected for network-infrastructure
services. This also rules out DHCP/mDNS-style use cases and makes even unicast
DNS a proxied, version-sensitive deployment rather than a native network
service.

### 6. DNS server projects expect direct networking for correct behavior

AdGuard Home's Docker documentation requires port 53 for plain DNS and says
host networking is needed if the service must see original client IP addresses.
Pi-hole's Docker networking documentation similarly frames host networking or
macvlan as the direct-attachment models.

Sources:

- [AdGuard Home Docker documentation](https://adguard-dns.io/kb/adguard-home/docker/)
- [Pi-hole Docker DHCP and network modes](https://docs.pi-hole.net/docker/DHCP/)

Those assumptions are satisfied by Linux hosts, not by Docker Desktop for
Windows.

## Architectural consequences

1. **Windows Docker Desktop is excluded from the DNS serving cluster.**
   It must not count as a DNS HA node and must not be advertised through DHCP
   or Tailscale as a resolver.

2. **The Raspberry Pi becomes the minimum viable local DNS node, not a full-chain replacement.**
   The existing `dns-lite` chain is the correct Pi-sized deployment model:
   AdGuard Home followed by Unbound recursive/DNSSEC resolution. A Raspberry Pi 2
   cannot host the full AdGuard/dnsdist/CoreDNS/multi-tier chain, so removing
   Windows leaves the LAN with reduced local DNS functionality until a capable
   Linux DNS host or VM is deployed.

3. **A capable Linux node is required for the full local DNS chain.**
   The full chain may run on a Linux server, workstation, or Proxmox VM. Until
   then, the cloud Linux chain is the full-featured DNS implementation and the
   Pi is the local reduced-chain availability layer.

4. **A keepalived VIP requires two Linux DNS nodes.**
   Windows cannot be one of the pair. Until a second Linux node exists, there
   is no real local DNS HA pair; the Pi is a single local resolver and should
   be documented as such.

5. **The cloud Linux DNS cluster remains valid.**
   OCI/Linux Tailscale exposure is unaffected. The cloud cluster is not a
   substitute for local DNS during internet/Tailscale outages, so local Linux
   DNS remains necessary.

6. **Windows hosts are DNS consumers, not DNS providers.**
   They should receive the Pi/Linux resolver addresses through DHCP or static
   resolver configuration.

7. **Do not use destructive service workarounds.**
   Do not disable HNS, SharedAccess/ICS, WSL networking, or Docker networking
   to free port 53. Do not depend on service start ordering. Do not treat a
   successful bind after such manipulation as a supported deployment.

8. **Non-standard ports are not a LAN substitute.**
   Publishing AdGuard/CoreDNS inside Windows Docker on a high port may still be
   useful for development or container-local experiments, but normal DNS clients
   cannot be told to use a non-standard port through ordinary DHCP DNS options.
   Such a deployment must never be represented as LAN DNS service.

## Revised local DNS target topology

| Role | Supported platform | Notes |
|------|--------------------|-------|
| Local interim resolver | Raspberry Pi | `dns-lite` on `minime01`; preserves local resolution/filtering, not the full chain |
| Local full-chain node | Capable Linux host/VM, future | Required to restore the complete local multi-tier DNS design |
| Local HA peer | Second Linux DNS host/VM, future | Required before keepalived DNS VIP is meaningful |
| Remote/cloud resolver | OCI Linux host | Tailscale-reachable; independent cluster |
| Windows Docker Desktop host | DNS consumer only | May run application containers; not a resolver dependency |

## Re-evaluation criteria

This constraint can be revisited only if Docker and Microsoft document a
supported model in which all of the following are true:

1. Windows/WSL/HNS no longer requires or conflicts with host port 53.
2. Docker Desktop provides direct host-interface or macvlan-equivalent
   networking for Linux containers on Windows.
3. UDP and TCP port 53 survive reboots, Docker upgrades, WSL starts/stops, and
   Windows networking service restarts without service-order manipulation.
4. LAN clients preserve sufficient source-IP visibility for per-client DNS
   policy.
5. The behavior is validated in an automated test matrix rather than a one-off
   manual success.

Until then, Windows Docker Desktop DNS-on-53 is a development experiment, not
part of the supported localnet architecture.
