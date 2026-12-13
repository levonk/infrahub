# Cross-Cluster DNS Failover

**Date:** 2026-08-09
**Status:** Proposed — not yet deployed
**Related:** `shared/docs/pipelines/dns/complete-dns-chain.mmd`, `shared/docs/pipelines/dns/requirements/dnssec-gap-and-unbound-fix.md`, `shared/docs/pipelines/dns/requirements/windows-docker-desktop-dns-constraint.md`

> **2026-12-11 update:** Windows Docker Desktop is no longer part of the
> local DNS serving plan. Public Docker/Microsoft evidence shows that port 53
> on Windows is entangled with WSL/Hyper-V Host Network Service and Internet
> Connection Sharing, and Docker Desktop's Linux-VM port forwarding is not a
> stable production DNS data plane. See
> `windows-docker-desktop-dns-constraint.md`. The local DNS cluster must be
> Linux nodes only. The Raspberry Pi is currently an interim reduced-capability
> `dns-lite` node, not a replacement for the full multi-tier chain. A capable
> Linux node is needed for the full local chain, plus a second Linux node before
> keepalived/VIP HA is meaningful.

## The Problem

The DNS stack runs on two clusters:

| Cluster | Location | Hosts | keepalived | Access |
|---------|----------|-------|------------|--------|
| **Local** | nl.<base> (LAN) | Linux DNS nodes — Pi `dns-lite` interim; capable Linux full-chain node and second HA node future | Planned only after two Linux DNS nodes exist | LAN clients use VIP when HA exists; otherwise direct Linux-node IPs |
| **Cloud** | cno.<base> (OCI) | OCI machine (single host) | No — single host | Tailscale clients use OCI Tailscale IP |

If the **cloud cluster's DNS stack fails**, Oracle nodes on OCI need a
fallback DNS resolver. They cannot use `dns.<base>` to find one —
**you can't use DNS to fix DNS.** The fallback must be configured as
hardcoded IP addresses.

## Constraint

**cno.<base> (OCI) must NOT have blanket access to the nl.<base> LAN.**
nl.<base> advertises specific services to cno.<base> — it does not
expose the entire LAN subnet. This rules out full Tailscale subnet routing
(`--advertise-routes=192.168.x.0/24`).

## Options

### Option 1: Direct Tailscale IP fallback (recommended)

Oracle nodes are configured with the Tailscale IPs of the local Linux
DNS nodes as fallback DNS servers, using literal IP addresses in
`/etc/resolv.conf` or systemd-resolved.

```
# Oracle node /etc/resolv.conf
nameserver 100.x.x.50    # OCI local DNS (primary)
nameserver 100.x.x.11    # Raspberry Pi/Linux local DNS (fallback 1)
# Add a second Linux DNS node here when one is deployed
```

**How it works:**
- OS resolver tries servers in order with a timeout (typically 1-5s)
- If OCI DNS is down, resolver falls back to the Raspberry Pi/Linux local DNS Tailscale IP
- If a second Linux DNS node exists, resolver can then fall back to that node
- No DNS lookup needed to find the fallback servers — they're literal IPs
- Only DNS port (53 or 5353) needs to be reachable via Tailscale

**What nl.<base> exposes to cno.<base>:**
- Nothing new. Tailscale already allows node-to-node connectivity.
- The Pi and any additional Linux DNS nodes must run the DNS stack and listen
  on their Tailscale IPs (or on all interfaces, with the DNS port reachable
  via Tailscale's node-to-node firewall).

**Pros:**
- No subnet routing — respects the no-blanket-LAN-access constraint
- No keepalived changes — uses existing Tailscale IPs
- Simple to configure (just resolv.conf entries)
- Works with existing Tailscale connectivity

**Cons:**
- Failover is not instant (OS resolver timeout, 1-5s)
- No transparent VIP — each node is a separate DNS server
- Each Linux DNS node must run the DNS stack independently
- If Tailscale itself is down, no cross-cluster failover works
  (but if Tailscale is down, the clusters can't reach each other anyway)

### Option 2: Scoped /32 subnet routing (documented, not recommended)

Instead of advertising the entire LAN subnet, advertise only the DNS VIP
as a `/32` route:

```yaml
# In localnet.yml for a Linux DNS node:
vpn_tailscale_advertise_routes:
  - "192.168.x.100/32"  # DNS VIP only, not the whole LAN
```

Oracle nodes (with `accept_routes: true`, which they already have) can
then reach the LAN VIP. keepalived failover between Linux DNS nodes works
transparently — Oracle nodes just point to the VIP.

**What nl.<base> exposes to cno.<base>:**
- Only the DNS VIP IP — not the rest of the LAN
- More surgical than full subnet routing, but still a route into the LAN

**Pros:**
- Transparent VIP failover (Oracle nodes see one IP, keepalived handles the rest)
- Only one IP exposed, not the whole subnet

**Cons:**
- **keepalived VIP + /32 route conflict:** If keepalived moves the VIP
  between Linux DNS nodes, the Tailscale subnet route must also move. Tailscale
  subnet routes are per-node — only the node that advertises the route
  can serve it. Both Linux DNS nodes would need to advertise the same /32,
  and Tailscale would need to handle the failover. This is not how
  Tailscale subnet routing is designed to work — it expects stable
  route ownership, not floating IPs.
- Requires Tailscale admin approval of the /32 route
- Still exposes a route into the LAN (even if scoped to one IP)
- Complex to operationalize correctly

**Why not recommended:** The /32 + keepalived VIP interaction is fragile.
Tailscale subnet routing was designed for stable subnet ownership, not
for VRRP floating IPs. Option 1 (direct Tailscale IPs) is simpler and
more reliable for this use case.

### Option 3: Full subnet routing (rejected)

Advertising the entire LAN subnet (`192.168.x.0/24`) via Tailscale would
give Oracle nodes access to every device on the nl.<base> LAN.

**Rejected because:** violates the constraint that cno.<base> must not
have blanket access to nl.<base> outside of advertised services.

## Recommendation

**Option 1 (direct Tailscale IP fallback).** It respects the no-blanket-access
constraint, requires no subnet routing, and uses existing Tailscale
connectivity. The only requirement is that the Pi and future Linux DNS nodes
run the DNS stack and listen on their Tailscale IPs.

### Configuration steps (future — not part of this documentation change)

1. Ensure the DNS stack (AdGuard/dnsdist/CoreDNS or the Pi-sized `dns-lite`
   chain) on the Pi and future Linux DNS nodes listens on the Tailscale
   interface (or on `0.0.0.0` with Tailscale firewall rules allowing the DNS
   port from Oracle nodes)
2. Configure Oracle nodes' `/etc/resolv.conf` or systemd-resolved with:
   - Primary: OCI local DNS Tailscale IP
   - Fallback 1: Raspberry Pi/Linux local DNS Tailscale IP
   - Fallback 2: second Linux DNS node Tailscale IP, when deployed
3. Test: stop OCI DNS stack, verify Oracle nodes fall back to local cluster
4. When a second Linux node exists: stop the first local DNS node and verify
   Oracle nodes fall back to the remaining Linux DNS node

## What this does NOT solve

- **Tailscale failure:** If Tailscale itself is down, the clusters can't
  reach each other. No cross-cluster failover is possible. Each cluster
  must be self-sufficient in this scenario.
- **Split-brain DNS:** If both clusters are up but can't reach each other,
  they serve independently. This is acceptable — DNS is eventually
  consistent and both clusters resolve the same external domains.
- **Config sync:** This doc covers failover only. Config and blocklist
  synchronization between full-chain Linux DNS nodes is implemented through
  the canonical publisher/controller-cache mechanism; see
  `dns-config-sync.md` and PRD FR-029.

## Automated failover testing

The manual test steps above (stop OCI DNS, verify fallback) should be
automated. The pattern follows desec-stack's e2e test approach (see
`dns-testing-strategy.md`):

### Test: cross-cluster failover

```python
def test_cross_cluster_failover(oci_node, local_dns_primary, local_dns_fallback):
    """Verify Oracle nodes fall back to local cluster when OCI DNS is down."""
    # 1. Baseline: OCI DNS resolves
    result = oci_node.run("dig +short example.com @100.x.x.50")
    assert result.returncode == 0
    assert result.stdout.strip() != ""

    # 2. Stop OCI DNS container
    oci_node.run("docker stop dns-adguard dns-dnsdist dns-coredns")

    # 3. Verify fallback to the Linux local DNS node (with timeout)
    # OS resolver timeout is typically 1-5s; allow 10s for test reliability
    result = oci_node.run(
        "dig +short +time=10 +tries=1 example.com",
        timeout=15
    )
    assert result.returncode == 0
    assert result.stdout.strip() != ""

    # 4. Restart OCI DNS
    oci_node.run("docker start dns-coredns dns-dnsdist dns-adguard")

    # 5. Verify primary is back
    result = oci_node.run("dig +short example.com @100.x.x.50")
    assert result.returncode == 0
```

### Test: change propagation verification

Inspired by desec-stack's `DESECSTACK_WATCHDOG_SECONDARIES` pattern —
after a config change, verify the change is visible from all clusters:

```python
def test_blocklist_change_propagates(local_cluster, cloud_cluster):
    """Verify blocklist changes propagate to both clusters."""
    # 1. Add a test domain to the blocklist
    test_domain = "failover-test.local"
    local_cluster.add_blocklist_entry(test_domain)

    # 2. Wait for blocklist compiler to publish
    local_cluster.wait_for_blocklist_update()

    # 3. Verify both clusters block the domain
    for cluster in [local_cluster, cloud_cluster]:
        result = cluster.query(test_domain)
        assert result.rcode == "NXDOMAIN"
```

These tests should live in the e2e test suite described in
`dns-testing-strategy.md`.
