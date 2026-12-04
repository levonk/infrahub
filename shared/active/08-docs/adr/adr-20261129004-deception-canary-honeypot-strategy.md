---
modeline: "vim: set ft=markdown:"
title: "ADR: Deception Strategy — Canary Tokens and Honeypots"
adr-id: "20261129004"
slug: "deception-canary-honeypot-strategy"
url: "https://github.com/levonk/infrahub/blob/master/shared/active/08-docs/adr/adr-20261129004-deception-canary-honeypot-strategy.md"
synopsis: "Use tightly controlled canary tokens and isolated honeypots as high-signal detection mechanisms without introducing real credentials, production access, or avoidable attack surface."
author: "https://github.com/levonk"
date-created: "2026-11-29"
date-updated: "2026-11-29"
date-review: "2027-05-29"
date-triggers: ["2026-11-29"]
version: "0.1.0"
status: "proposed"
aliases: []
tags: [doc/architecture/adr, security, deception, canary, honeypot, detection]
supersedes: []
superseded-by: []
related-to:
  - "adr-20261129001-exposure-risk-framework"
  - "adr-20261129005-incident-response-emergency-containment"
  - "adr-202608270001-pipeline-observability-strategy"
scope:
  impact-scope: [security-detection, canary-tokens, honeypots, monitoring, alerting, network-isolation]
  excluded-scope: [offensive-security-scanning, third-party-deception-services]
  client-scope: [all]
---

# Decision Record: Deception Strategy — Canary Tokens and Honeypots

- belongs in `shared/active/08-docs/adr/adr-*.md`

---

## Context

Preventive controls cannot prove that no attacker has entered a system. High-signal detection mechanisms are needed for events that should never occur in normal operation: use of a fake credential, access to a decoy document, connection to an internal-only decoy service, or exploitation of an isolated honeypot.

Canary tokens and honeypots can provide strong detection with low noise, but careless deployment creates risk. A decoy credential must never be real. A honeypot must not provide a bridge into production. A public honeypot can attract hostile traffic and must not share control planes, credentials, certificates, or network trust with real services.

## Constraints

- Canary material must never be a real credential or grant real access.
- Deception assets must be explicitly labeled and inventoried.
- Honeypots must be isolated from production networks and secrets.
- Alerting must be reliable; a canary that no one sees is noise, not detection.
- Public deception infrastructure requires explicit risk acceptance because it intentionally attracts probes.
- Deception systems must not capture or retain unnecessary personal data.
- Deception assets must not be used to scan, attack, or attribute third parties.

## Decision

Adopt canary tokens and tightly isolated honeypots as first-class security detection assets under the exposure risk framework.

### Canary classes

Approved classes include:

- `fake_credential` — syntactically plausible but nonfunctional credential or API key
- `canary_document` — document containing a unique access beacon or decoy secret reference
- `canary_dns` — unique hostname whose resolution indicates access or enumeration
- `canary_url` — unique endpoint whose access indicates disclosure or exploration
- `canary_database_record` — fake row/object that should never be queried in normal operation
- `canary_cloud_resource` — decoy object, key name, bucket object, or account artifact in a controlled cloud environment

Placement may include document stores, cloud storage, source repositories, endpoint filesystems, service volumes, backup locations, cloud control planes, and locations adjacent to secret storage. Placement adjacent to secrets must never cause the canary to be mistaken for a real secret by an operator or automation.

### Honeypot classes

Approved initial classes:

- `low_interaction_internal` — emulated service visible only inside a controlled internal segment
- `low_interaction_tailnet` — decoy service visible only through private mesh networking
- `web_canary_endpoint` — low-risk HTTP endpoint that records authorized-environment anomalies
- `public_honeypot` — intentionally internet-facing decoy, allowed only after explicit risk acceptance

Public honeypots must be isolated by design and must not share production credentials, certificates, secrets, networks, backup systems, or administrative control planes.

### Required metadata

```yaml
deception:
  enabled: true
  asset_type: fake_credential
  placement: service-volume
  real_access: false
  isolation: internal_only
  alert_destination: security-alerts
  owner: infrahub
  deployed_by: ansible-role-or-runbook
  last_tested: "2026-11-29"
  test_cadence: monthly
```

For honeypots, metadata must also include network segment, ingress exposure, egress policy, logging destination, and rollback/removal procedure.

### Alert handling

Any canary trigger is treated as suspicious until triaged because normal users and automation should never touch it. Alert handling must include:

- source network/asset where available
- time and trigger type
- whether source was internal, tailnet, LAN, or public
- what credential/document/endpoint was used
- immediate containment recommendation
- suppression only for documented test windows

Canary tests must be marked as tests so expected triggers do not create false incident confidence.

### Egress and containment

Honeypots must have restrictive egress. They should normally be unable to initiate outbound connections except to required logging/alerting infrastructure. If malware or an attacker uses a honeypot to attack others, that is a containment failure.

Honeypot compromise must not expose production data. Persistent storage should be minimal, encrypted where appropriate, and regularly reset.

## Consequences

### Positive

- High-signal detection for credential theft, unauthorized access, lateral movement, and data exposure.
- Low operational noise compared with broad anomaly detection.
- Useful validation that monitoring and alerting paths work.
- Deception assets become visible in inventory rather than forgotten traps.

### Negative

- Additional assets and tests must be maintained.
- Public honeypots attract hostile traffic and require careful containment.
- False deployment mistakes can turn a decoy into real exposure.

### Risks

- A poorly isolated honeypot can become a launchpad.
- Token payload handling may capture third-party data; retention must be minimized.
- Too many canaries without ownership create alert fatigue.

## Implementation outline

1. Add deception metadata to the exposure/security inventory.
2. Start with low-risk canary DNS/URL/document tokens in controlled locations.
3. Deploy no public honeypot until isolation and alerting are validated.
4. Add an internal or tailnet-only low-interaction honeypot behind restrictive egress.
5. Test alert paths monthly and record `last_tested`.
6. Add project-lint validation that deception assets are labeled, isolated, and contain no real secrets.
