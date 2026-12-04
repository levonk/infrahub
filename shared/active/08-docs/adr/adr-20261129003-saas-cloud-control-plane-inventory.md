---
modeline: "vim: set ft=markdown:"
title: "ADR: SaaS and Cloud Control-Plane Security Inventory"
adr-id: "20261129003"
slug: "saas-cloud-control-plane-inventory"
url: "https://github.com/levonk/infrahub/blob/master/shared/active/08-docs/adr/adr-20261129003-saas-cloud-control-plane-inventory.md"
synopsis: "Maintain a machine-readable inventory of SaaS and cloud control planes, including Cloudflare Pages and Workers, so externally deployed assets, privileged access, data custody, and breach exposure are reviewed as part of infrahub security posture."
author: "https://github.com/levonk"
date-created: "2026-11-29"
date-updated: "2026-11-29"
date-review: "2027-05-29"
date-triggers: ["2026-11-29"]
version: "0.1.0"
status: "proposed"
aliases: []
tags: [doc/architecture/adr, security, saas, cloud, cloudflare, inventory, third-party-risk]
supersedes: []
superseded-by: []
related-to:
  - "adr-20261129001-exposure-risk-framework"
  - "adr-20261129002-backup-creation-retention-protection"
  - "adr-20260624001-hybrid-sensitive-information-storage"
scope:
  impact-scope: [cloudflare, aws, google-cloud, oracle-cloud, github, saas-inventory, security-review, external-assets]
  excluded-scope: [vendor-selection, procurement, privacy-removal-requests]
  client-scope: [all]
---

# Decision Record: SaaS and Cloud Control-Plane Security Inventory

- belongs in `shared/active/08-docs/adr/adr-*.md`

---

## Context

Infrahub primarily models services running on managed hosts or in containers. Some attack surface and control-plane risk does not appear in that model. Cloudflare may control DNS, certificates, WAF, tunnels, Zero Trust, Pages, Workers, object storage, and default public domains. GitHub may control source code, CI/CD credentials, releases, and deployment permissions. AWS, Google Cloud, Oracle Cloud, Tailscale/NetBird, OpenAI/Anthropic, payment providers, social platforms, and other SaaS services may hold user data, issue credentials, or control infrastructure.

These services can deploy internet-facing assets without creating a host or container entry in infrahub. Cloudflare Pages and Workers are especially important examples: a Pages preview deployment or `workers.dev` route can be public even when no infrahub host listens publicly.

A service catalog limited to managed hosts therefore undercounts attack surface and third-party risk.

## Constraints

- The inventory must not store secret values.
- Client-specific account names, identifiers, and values live in client configuration, not shared defaults.
- Inventory must distinguish control planes, deployed external assets, and ordinary SaaS data stores.
- Static inventory cannot prove current vendor configuration; runtime reconciliation is required where APIs exist.
- External asset inventory must feed the exposure risk framework rather than becoming a separate silo.
- Privacy-removal or external communication workflows are outside this ADR.

## Decision

Adopt a machine-readable SaaS and cloud control-plane inventory as part of infrahub's security posture model. The inventory covers account-level control planes and the external resources deployed inside them.

### Inventory classes

Each account or service must be classified as one or more of:

- `identity_provider`
- `dns_network_control`
- `cloud_control_plane`
- `source_control_ci_cd`
- `ai_provider`
- `payment_or_financial`
- `data_store`
- `communication`
- `social_or_public_profile`
- `security_service`
- `monitoring_or_status`
- `other_saas`

### Required account metadata

```yaml
saas_accounts:
  - name: cloudflare-main
    provider: cloudflare
    classes: [dns_network_control, cloud_control_plane, security_service]
    owner: owner
    data_classification: sensitive
    control_plane: true
    criticality: critical
    mfa_status: required
    sso_status: not_applicable
    breach_monitoring: vendor-security-feed
    recovery_documented: true
    last_reviewed: "2026-11-29"
    review_cadence: monthly
```

No credential values are stored. Token entries reference vault variable names or external secret-store identifiers only.

### Cloudflare resource inventory

Cloudflare resources must be represented as external assets when they create attack surface, store data, or control access. Include at least:

- DNS zones and records
- Pages projects and Pages Functions
- Workers and Worker routes
- `pages.dev` and `workers.dev` default domains
- preview deployments
- Access/Zero Trust applications
- Tunnels
- R2 buckets
- KV namespaces
- D1 databases
- Queues
- Durable Objects
- WAF rulesets
- API tokens

Example shape:

```yaml
cloudflare_resources:
  - resource_type: pages
    name: example-site
    account_ref: cloudflare-main
    environment: production
    custom_domains: [example.com]
    default_domain_enabled: false
    preview_deployments: restricted
    deploy_method: github-actions
    source_repo: https://github.com/example/example-site
    exposure:
      reachability: public_unauthenticated
      public_reason: public website
    criticality: medium
```

Worker metadata should additionally inventory bindings to R2, KV, D1, Queues, Durable Objects, secrets by name, routes, and whether the Worker can bypass origin protections.

### Review checks

Runtime review should verify, where APIs permit:

- MFA/root-account posture
- account recovery and break-glass configuration
- API token scope, age, and usage
- OAuth grants and installed applications
- audit logging availability and retention
- unexpected public assets or default domains
- drift between inventory and vendor reality
- vendor security incidents or breach disclosures affecting stored data
- billing/quota anomalies that may indicate abuse

Static lint can validate completeness and freshness of inventory metadata, but cannot prove the vendor-side reality.

## Consequences

### Positive

- Cloudflare Pages/Workers and similar external assets become visible in exposure review.
- SaaS and cloud control-plane compromise is prioritized appropriately.
- Token and account review becomes repeatable.
- Breach monitoring is tied to what data each provider actually holds.
- Inventory drift can be detected by comparing intended and vendor-observed resources.

### Negative

- Inventory requires ongoing maintenance.
- Some providers expose incomplete APIs, requiring manual confirmation.
- Account-criticality judgments may need periodic adjustment.

### Risks

- Inventory itself becomes sensitive reconnaissance material and must be protected appropriately.
- Incomplete API coverage can produce false confidence.
- Vendor incident feeds may be delayed or incomplete.

## Implementation outline

1. Define the SaaS account and external-resource schemas.
2. Inventory Cloudflare first because it controls DNS and public exposure.
3. Add GitHub, Oracle Cloud, Tailscale/NetBird, AWS, Google Cloud, and AI providers.
4. Represent Cloudflare Pages/Workers resources in the exposure catalog.
5. Add project-lint validation for required metadata and stale reviews.
6. Add runtime reconciliation against provider APIs after the schema stabilizes.
