---
modeline: "vim: set ft=markdown:"
title: "ADR: Incident Response and Emergency Containment"
adr-id: "20261129005"
slug: "incident-response-emergency-containment"
url: "https://github.com/levonk/infrahub/blob/master/shared/active/08-docs/adr/adr-20261129005-incident-response-emergency-containment.md"
synopsis: "Define severity levels, evidence handling, communications boundaries, and pre-approved reversible containment actions so security response can be fast without bypassing infrahub's host-mutation safeguards."
author: "https://github.com/levonk"
date-created: "2026-11-29"
date-updated: "2026-11-29"
date-review: "2027-05-29"
date-triggers: ["2026-11-29"]
version: "0.1.0"
status: "proposed"
aliases: []
tags: [doc/architecture/adr, security, incident-response, containment, emergency-change]
supersedes: []
superseded-by: []
related-to:
  - "adr-20261129001-exposure-risk-framework"
  - "adr-20261129002-backup-creation-retention-protection"
  - "adr-20261129004-deception-canary-honeypot-strategy"
scope:
  impact-scope: [security-operations, incident-response, containment, deployment-workflows, alerting]
  excluded-scope: [legal-notification-decisions, public-disclosure-text, forensic-vendor-selection]
  client-scope: [all]
---

# Decision Record: Incident Response and Emergency Containment

- belongs in `shared/active/08-docs/adr/adr-*.md`

---

## Context

Infrahub has strong host-mutation and deployment safeguards. Those safeguards prevent accidental damage, but security response sometimes requires rapid reversible containment: removing a public route, placing a service behind SSO, disabling a listener, revoking a token, or isolating a host segment.

Without an incident-response decision, every urgent action risks either unsafe improvisation or harmful delay. The correct response depends on severity, confidence, reversibility, evidence preservation, and whether the action affects external parties.

## Constraints

- Existing host-mutation and deployment rules remain the default.
- Emergency containment should prefer reversible actions with narrow blast radius.
- Data deletion, destructive actions, public disclosure, and external communication require explicit owner approval.
- Evidence must be preserved when doing so does not increase ongoing harm.
- Automation may recommend containment but must not exceed explicitly delegated authority.
- Backup integrity and alerting must be protected during incidents.

## Decision

Adopt a severity-driven incident-response model with pre-defined containment authority boundaries.

### Severity levels

| Severity | Examples | Response posture |
|---|---|---|
| `sev1_critical` | Active exploitation, public credential/secret exposure, control-plane compromise, ransomware/destruction in progress | Immediate containment evaluation; notify owner urgently; preserve evidence |
| `sev2_high` | Confirmed pre-auth exploit path, sensitive-data exposure, public admin bypass, critical internet-facing vulnerability without exploit evidence | Same-day containment or mitigation plan |
| `sev3_medium` | Exploitable internal issue, outdated high-risk software, unexpected exposure without evidence of compromise | Scheduled remediation with increased monitoring |
| `sev4_low` | Hardening gap, informational exposure, low-impact misconfiguration | Normal maintenance queue |

Confidence is tracked separately from severity. A low-confidence severe possibility should trigger validation before broad disruption unless the cost of delay is high and containment is reversible.

### Pre-approved reversible containment candidates

Subject to owner acceptance of this ADR and implementation-specific runbooks, the following are preferred containment candidates because they are generally reversible:

- remove or disable a public reverse-proxy route
- require SSO or stronger authentication in front of a route
- restrict a route to tailnet/LAN where the service does not require public access
- disable a newly exposed listener at the service or firewall layer
- revoke or rotate a specific exposed token type using existing secret-management workflows
- isolate a honeypot or already-segmented test workload
- pause a noncritical deployment pipeline when supply-chain compromise is suspected

These actions still require implementation through the normal committed Ansible/deployment path unless an incident runbook explicitly delegates faster authority.

### Actions requiring explicit owner approval

The following always require explicit approval:

- deleting or overwriting data
- shutting down a production host or broad service group
- blocking large IP ranges or geographic regions where legitimate users may be affected
- public vulnerability disclosure
- contacting a vendor, upstream project, hosting provider, data broker, or external party
- initiating legal, abuse-report, takedown, or privacy-removal processes
- resetting credentials broadly across users or systems
- actions that may destroy forensic evidence

### Evidence preservation

Before disruptive containment, capture the minimum useful evidence when safe:

- timestamps and source of detection
- relevant service, host, route, account, and asset identifiers
- logs or request samples with secrets redacted
- deployed version/commit/image digest
- observed exposure state
- canary/honeypot trigger details
- containment action taken and rollback path

Do not delay urgent containment merely to create a complete forensic image. Evidence preservation is important, but stopping active harm takes priority.

### Emergency update exception

Routine update workflows prefer releases at least two days old. For `sev1_critical` or high-confidence `sev2_high` issues, an emergency security release may be deployed before it reaches the normal age threshold when:

- the vulnerability is actively exploited or critical,
- the release is an official vendor security fix,
- the affected service is backed up or rollback tags exist,
- a focused smoke test is defined,
- the owner approves unless a runbook explicitly delegates the action.

The exception and verification result must be documented in the incident record.

### Alerting and dead-man checks

Incident response depends on trustworthy notification. The framework requires:

- urgent escalation path independent of ordinary chat where practical
- periodic notification-path tests
- dead-man alerts for missing scans and backups
- explicit handling when monitoring/logging/alerting itself is impaired
- canary triggers routed as high-priority detections

### Post-incident review

Every `sev1_critical` and `sev2_high` incident receives a short post-incident record containing:

- root cause or best-current hypothesis
- exposure window
- evidence summary
- containment and recovery actions
- whether backup/restore was needed
- control gaps and follow-up items
- whether ADRs, metadata, runbooks, linters, or deployment workflows need updates

## Consequences

### Positive

- Security response can be fast without improvising authority boundaries.
- Reversible containment is favored over destructive or broad actions.
- Evidence handling and external communications have clear limits.
- Emergency security updates can bypass the routine age gate under controlled conditions.

### Negative

- Some incidents may still require waiting for owner approval.
- Runbooks and severity classification need periodic exercise.
- Additional incident records create operational overhead.

### Risks

- Overly broad pre-approval could violate host-mutation safeguards; implementation must stay narrow.
- Under-approval could delay containment of active exploitation.
- Incomplete evidence capture may limit post-incident learning.

## Implementation outline

1. Create incident severity and containment runbooks for the highest-risk control planes.
2. Define exact reversible containment implementations through Ansible roles/playbooks.
3. Integrate canary and exposure findings with severity labels.
4. Add incident-record templates.
5. Exercise one simulated sev2 containment path before granting any automation broader authority.
