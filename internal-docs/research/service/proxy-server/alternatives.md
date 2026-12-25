# proxy-server Alternatives

Research date: 2026-12-24

| Criteria | samiahraf/proxy-server | bluet/proxybroker2 | h1w/proxy-pool | jhao104/proxy_pool | ArnabXD/aproxy |
|---|---|---|---|---|---|
| URL | https://github.com/samiahraf/proxy-server | https://github.com/bluet/proxybroker2 | https://github.com/h1w/proxy-pool | https://github.com/jhao104/proxy_pool | https://github.com/ArnabXD/aproxy |
| License | MIT | Apache-2.0 | MIT | MIT | GPL-3.0 |
| Maintenance | Created 2026-12-21; unproven | Active successor to ProxyBroker | Maintained but small | Mature but slow-moving | Very small project |
| Source breadth | ~544 source entries | ~50 sources | Modest configured lists | ~20–30 fetchers | Few sources |
| Verification | TCP then real HTTP through proxy | Deep judge/anonymity checks | Real HTTP/HTTPS checks and score | Periodic validation | Concurrent checks |
| API | Yes | Library/server; no polished REST UI | FastAPI REST | REST, but unsafe mutation semantics | REST/rotating proxy |
| Dashboard | Yes, plus React console | No | No | No first-party dashboard | No |
| Docker support | None upstream | Not first-class | Good | Official image + Redis | Dockerfile |
| Dependency risk | Low Python core; high provenance/frontend risk | Moderate, best-audited | Low/moderate | Low/moderate + Redis | Low/moderate |
| Fit for requested shape | Best functional fit | Needs custom API/UI | Simple but limited | Poor fit | Different model |

## Decision matrix

`bluet/proxybroker2` is the most credible conservative engine, but it lacks
the requested dashboard and requires substantial wrapper work.
`h1w/proxy-pool` is the cleanest operations fit but has narrower source
coverage and no dashboard. `jhao104/proxy_pool` is rejected because it adds a
Redis dependency, exposes mutation through GET routes, has no dashboard, and
its source selection is not aligned with this use case. `aproxy` is a rotating
proxy server more than a broad collector/dashboard.

## Verdict

Use `samiahraf/proxy-server` as a **pinned, hardened adaptation** because it
is the only option that closely matches the requested collector + health
checker + API + dashboard shape. The deciding risks are provenance and
packaging immaturity, not fundamental architecture. Those risks are mitigated
by commit pinning, a locally generated pnpm lockfile, reverse-proxy
authentication, endpoint restriction, non-root container execution, resource
limits, and tailnet-only exposure.
