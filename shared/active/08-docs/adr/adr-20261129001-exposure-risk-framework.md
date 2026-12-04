---
modeline: "vim: set ft=markdown:"
title: "ADR: Exposure Risk Framework"
adr-id: "20261129001"
slug: "exposure-risk-framework"
url: "https://github.com/levonk/infrahub/blob/master/shared/active/08-docs/adr/adr-20261129001-exposure-risk-framework.md"
synopsis: "Define a machine-readable exposure and security-criticality model for services, external assets, and control planes so reviews prioritize exploitable risk from a shared source of truth."
author: "https://github.com/levonk"
date-created: "2026-11-29"
date-updated: "2026-11-29"
date-review: "2027-05-29"
date-triggers: ["2026-11-29"]
version: "0.1.0"
status: "proposed"
aliases: []
tags: [doc/architecture/adr, security, exposure, risk, attack-surface, inventory]
supersedes: []
superseded-by: []
related-to:
  - "adr-20260625001-infrastructure-consolidation"
  - "adr-20260624001-hybrid-sensitive-information-storage"
  - "adr-202608270001-pipeline-observability-strategy"
scope:
  impact-scope: [service-catalog, security-review, exposure-inventory, cloud-assets, project-lint, monitoring]
  excluded-scope: [backup-policy-detail, incident-response-procedure, deception-implementation]
  client-scope: [all]
---

# Decision Record: Exposure Risk Framework

- belongs in `shared/active/08-docs/adr/adr-*.md`

---

## Context

Infrahub already consolidates service names, machines, categories, ports, domains, networks, and storage in `shared/active/02-config/ansible/infrastructure/*.yml`, with client-specific values in client submodules. This produces a useful service catalog, but it does not yet answer the security questions needed for consistent review:

- Who can reach a service: the public internet, LAN/Wi-Fi, tailnet, loopback, or only other containers?
- Is authentication required before reaching it?
- What data or control would be exposed if it were compromised?
- Is the service a security control plane whose compromise or outage has fleet-wide impact?
- Which public exposure is intentional, and why?
- Does observed reality match intended configuration?
- Which certificates, domains, Cloudflare resources, SaaS resources, or externally deployed assets are part of the attack surface?

Security review needs a shared, machine-readable model rather than bot-specific memory or ad hoc notes. The model must distinguish **reachability** from **criticality**: a backup system may be internal-only yet more important than a public application, while a public application may be less important than an internal authentication or vault service.

## Constraints

- `shared/` remains client-agnostic; client-specific values live in client submodules.
- No secrets may be stored in exposure metadata or generated reports.
- IPs, ports, domains, networks, and storage continue to use the consolidated `infra_*` variable model.
- Exposure metadata must be useful both to static validation and runtime assessment.
- Public exposure must be explicitly justified, not inferred as intentional merely because it exists.
- Cloud/SaaS assets that do not run as containers or hosts still count as attack surface.
- Security control planes need independent classification even when their network exposure is low.

## Decision

Adopt a two-dimensional exposure risk model consisting of **network reachability** and **security criticality**. The model is metadata attached to services and external assets, stored in infrahub as the source of truth and rendered into generated human-readable catalogs.

### Reachability classes

Every service or externally deployed asset must have exactly one primary reachability class:

| Reachability | Meaning | Examples |
|---|---|---|
| `public_unauthenticated` | Internet reachable without required authentication | Public website, open API, public webhook endpoint |
| `public_authenticated` | Internet reachable only after authentication or identity enforcement | SSO-protected application, authenticated public API |
| `public_other_port` | Internet reachable on a non-standard or non-HTTP service port | Game server, remote access service, database mistakenly exposed |
| `lan_exposed` | Reachable from LAN, Wi-Fi, or local network clients | Local admin interface, printer/IoT interface |
| `tailnet_only` | Reachable only through Tailscale/NetBird or equivalent private mesh | Internal dashboard, private SSH |
| `loopback_only` | Bound only to localhost on its host | Local database port, Temporal UI bound to loopback |
| `internal_only` | Reachable only within a container network or isolated internal network | Redis, Postgres, internal queue |

Additional attributes may refine reachability, but must not replace it: IPv6, Cloudflare proxying, VPN exit path, split-horizon DNS, firewall rules, or exposure through a tunnel.

### Security criticality dimensions

Every service or asset must also declare the control and data dimensions that determine priority independent of reachability:

```yaml
security:
  control_plane: true
  control_functions:
    - authentication
  criticality: critical
  blast_radius: fleet_wide
  data_classification: sensitive
```

Recommended control functions include:

- `authentication`
- `secrets`
- `backup`
- `monitoring`
- `logging`
- `alerting`
- `dns`
- `network_control`
- `cloud_control`
- `ci_cd`
- `deployment`
- `deception`
- `none`

Recommended criticality values are `low`, `medium`, `high`, and `critical`. Recommended blast-radius values are `single_service`, `single_host`, `service_pipeline`, `client_wide`, `fleet_wide`, and `external_users`.

Control-plane compromise or outage may outrank a nominally more severe issue in an ordinary service. For example, a medium-confidence authentication bypass in SSO, a missing immutable backup copy, or blinded alerting may take priority over a higher-severity bug in a low-value internal application.

### Data classification

Use these classes consistently across service, backup, SaaS, and exposure inventories:

| Class | Meaning |
|---|---|
| `public` | Intended for public disclosure |
| `internal` | Non-public operational data with low sensitivity |
| `private` | Personal, household, user, or business-private data |
| `sensitive` | Data whose exposure creates meaningful security/privacy harm |
| `secrets` | Credentials, keys, tokens, recovery material, or data equivalent to them |

A system containing backups of secrets is classified as `secrets` even if the backup application itself does not use those secrets operationally.

### Risk priority

Initial prioritization uses:

```text
risk = reachability × exploitability × data/control sensitivity × confidence
```

Recommended modifiers:

- increase for CISA KEV or evidence of active exploitation
- increase for pre-authentication remote code execution or credential disclosure
- increase for control-plane functions with `criticality: high` or `critical`
- increase for public exposure not justified by `public_reason`
- decrease for strong authentication, hardened segmentation, and reproducible evidence that exploitation is blocked
- decrease only when compensating controls are deployed and verified, not merely documented

The output is a review queue, not a claim of precise numeric probability. Findings must retain evidence and confidence so humans can audit prioritization.

### Required exposure metadata

Service metadata should support this shape, with exact field placement determined during schema implementation:

```yaml
security:
  exposure:
    reachability: tailnet_only
    ingress: traefik
    authentication: authelia
    public_reason: ""
  control_plane: false
  control_functions: [none]
  criticality: medium
  blast_radius: service_pipeline
  data_classification: private
  review_cadence: monthly
  last_reviewed: "2026-11-29"
  security_doc: internal-docs/research/service/example/security.md
```

Rules:

1. `public_reason` is required for every `public_*` reachability class.
2. `authentication` is required for `public_authenticated` and should be explicit for LAN-exposed services.
3. `control_plane: true` requires at least one non-`none` control function.
4. `criticality: high` or `critical` requires either `security_doc` or an explicit exception.
5. `data_classification: secrets` requires a secret-storage reference by variable name, never a value.
6. External Cloudflare/SaaS resources must be represented even when they do not map to a host or container.

### Intended versus observed reconciliation

The metadata expresses intended exposure. Runtime assessment must compare it with observed exposure from DNS, Cloudflare, reverse-proxy configuration, firewall/NAT rules, host listeners, IPv6, cloud resources, and external scans.

A mismatch is a finding even when observed exposure is narrower than intended, because narrow exposure may indicate broken routing or failed authentication. A mismatch that broadens exposure is higher priority.

### Generated documentation

The source of truth remains machine-readable infrahub configuration. Generated documentation should include:

- a shared/default exposure catalog
- a client/deployed exposure catalog
- sections ordered by public unauthenticated, public authenticated, other public ports, LAN/Wi-Fi, tailnet-only, control-plane systems, and internal-only services
- links from each service to its detailed security research document where present

Bot memory must not become the canonical inventory. Bots read infrahub and report drift.

## Consequences

### Positive

- Security review has a consistent prioritization model.
- Public exposure becomes intentional and auditable.
- Control-plane systems receive priority even when not internet-facing.
- Static lint can validate incomplete metadata while runtime scans verify observed reality.
- Cloudflare Pages/Workers and other non-host assets can join the same risk model.

### Negative

- Service metadata becomes more verbose.
- Initial adoption requires backfilling many services.
- Some reachability states require runtime evidence and cannot be fully known statically.

### Risks

- Incorrect metadata can create false confidence. Runtime reconciliation is mandatory.
- A rigid scoring model can miss context. Scores guide review but do not override evidence or owner judgment.
- Exposure documentation must avoid revealing sensitive topology or secrets publicly.

## Implementation outline

1. Define the exposure/security schema in shared infrastructure configuration.
2. Backfill high-risk and control-plane services first.
3. Generate a security exposure catalog from the schema.
4. Add project-lint validation for required fields and impossible combinations.
5. Add runtime reconciliation jobs after the metadata model is stable.
6. Expand inventory to Cloudflare, SaaS, endpoint/browser, and deception assets.
