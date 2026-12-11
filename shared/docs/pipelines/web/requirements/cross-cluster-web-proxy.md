# Cross-Cluster Web Proxy Topology

**Date:** 2026-08-10
**Status:** Proposed
**Related:** `shared/docs/pipelines/web/complete-web-proxy-chain.mmd`, `shared/docs/pipelines/dns/requirements/cross-cluster-dns-failover.md`

## The Topology

The web proxy chain runs on two clusters. It mirrors the DNS chain's local/cloud separation, but not its platform constraints:

| Cluster | Location | Host | Chain | Clients |
|---------|----------|------|-------|---------|
| **Local** | nl.<base> (LAN) | dtop202311 (Windows) for explicit proxy; Linux host required for transparent interception | Full proxy services | LAN clients |
| **Cloud** | cno.<base> (OCI) | oci-cloud-server | Full chain | Tailscale clients |

Both clusters run the complete chain independently:
- MITM proxy (HTTPS decryption)
- Privoxy (content filtering)
- Varnish (caching)
- Gost (egress multiplexer)
- Tor SOCKS5 (shared with the DNS chain when colocated; see dependency caveat below)

## Why No Cross-Cluster Failover (unlike DNS)

The DNS chain has cross-cluster failover via direct Tailscale IPs (see
`../../dns/requirements/cross-cluster-dns-failover.md`). The web proxy chain
does **not** have cross-cluster failover because:

1. **Stateful sessions**: MITM proxy maintains TLS sessions with clients.
   Failover would break active HTTPS connections, causing certificate
   errors and data corruption.

2. **Cache state**: Varnish maintains an in-memory and on-disk cache.
   Failover would lose the cache, causing a burst of upstream requests.

3. **CA certificate mismatch**: Each cluster has its own MITM CA. If a
   client fails over to the other cluster's proxy, the client's trust
   store won't have the other cluster's CA, causing TLS errors.

4. **Client configuration**: Clients are configured with a specific proxy
   address (explicit proxy mode). Changing the proxy address on failover
   requires client reconfiguration, which isn't automatic.

5. **Different trust domains**: The local cluster serves LAN clients
   (trusted), while the cloud cluster serves Tailscale clients (also
   trusted, but a different network). Mixing them would violate network
   isolation.

## What happens if a cluster's proxy fails?

| Failure | Impact | Recovery |
|---------|--------|----------|
| Local proxy fails | LAN clients lose web proxy | Fix local proxy — no failover to cloud |
| Cloud proxy fails | Tailscale clients lose web proxy | Fix cloud proxy — no failover to local |
| Both fail | All clients lose web proxy | Clients fall back to direct internet access (if configured) |

## Client Configuration

### LAN clients (local cluster)

```
Proxy: 192.168.x.x:3128 (ad-blocking) or 192.168.x.x:3127 (transparent)
CA: Local cluster MITM CA (downloaded from ca.nl.<base>)
```

### Tailscale clients (cloud cluster)

```
Proxy: 100.90.22.85:3128 (ad-blocking) or 100.90.22.85:3127 (transparent)
CA: Cloud cluster MITM CA (downloaded from ca.cno.<base>)
```

### Transparent mode (nftables)

For transparent mode, nftables on a Linux interception host redirects port 80/443 to the
local MITM proxy. No client configuration needed (except CA trust). Windows Docker
Desktop cannot provide this Linux nftables data plane; a Windows proxy deployment
is limited to explicit-proxy/high-port operation unless a separate Linux interception
host performs the redirect.

## DNS/Tor dependency caveat — 2026-12-11

The original design colocated the local DNS chain, its Tor SOCKS5 container,
and the local web proxy chain on the same Windows Docker network. That
colocation assumption is withdrawn for DNS: the DNS chain now belongs on Linux
nodes. A Windows web-proxy container cannot use the old DNS-chain container IP
(`172.26.255.70`) across hosts. Before deploying the full local web proxy
chain, either expose a Tor SOCKS5 endpoint from a Linux DNS/proxy node in a
supported way or deploy a proxy-local Tor instance. Do not silently assume the
old container IP is reachable.

## DNS Integration

> **2026-12-11 platform correction:** the local web proxy may run on
> dtop202311 for explicit-proxy/high-port service, but transparent interception
> still requires a Linux nftables host. Local DNS no longer runs on Windows:
> Windows Docker Desktop is excluded from client-facing port-53 DNS service; see
> `shared/docs/pipelines/dns/requirements/windows-docker-desktop-dns-constraint.md`.

Each cluster's web proxy chain uses its own DNS chain for resolution:
- Local cluster → local DNS chain (AdGuard/dnsdist/CoreDNS on supported Linux DNS nodes; the Windows web-proxy host is a DNS consumer, not the DNS provider)
- Cloud cluster → cloud DNS chain (AdGuard/dnsdist/CoreDNS on OCI)

If the local DNS chain fails, the web proxy chain on that cluster will also
fail to resolve domains. The DNS chain has its own cross-cluster failover
(see `../../dns/requirements/cross-cluster-dns-failover.md`), but the web proxy
chain itself does not fail over.

## Future: Shared CA across clusters

If cross-cluster failover is ever needed, the first step would be to share
the MITM CA across both clusters. This could be done by:
1. Generating the CA once
2. Storing it in a shared vault
3. Deploying the same CA to both clusters' MITM proxies

This would eliminate the CA mismatch problem but not the stateful session
and cache state problems. Full failover would still require a shared cache
backend (e.g., Redis) and session synchronization, which is out of scope.
