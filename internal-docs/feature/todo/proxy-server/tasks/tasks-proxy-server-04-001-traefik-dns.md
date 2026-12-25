---
story_id: "04-001"
story_title: "Wire ProxyFarm into Windows Traefik and Cloudflare DNS"
story_name: "traefik-dns"
prd_name: "proxy-server"
prd_file: "internal-docs/feature/todo/proxy-server/feat-20261224-proxy-server.md"
phase: 4
parallel_id: 2
branch: "feature/current/proxy-server/story-04-001-traefik-dns"
status: "todo"
dependencies: ["02-001", "03-001"]
parallel_safe: false
modules: ["traefik", "cloudflare-dns", "windows"]
priority: "MUST"
risk_level: "medium"
tags: ["traefik", "dns", "proxyfarm"]
create-date: "2026-12-24"
update-date: "2026-12-24"
---

## Summary

Add Windows Traefik dynamic routing for the ProxyFarm console and API domains
and wire the required Cloudflare DNS records.

## Required implementation

- Add `proxyfarm-nl.yml.j2` or equivalent under
  `roles/proxy_traefik_windows/templates/dynamic/`.
- Console domain `proxyfarm.nl.{{ infra_domain_base }}`:
  - HTTP→HTTPS redirect;
  - HTTPS router through valid cert resolver;
  - Authelia middleware when enabled;
  - backend `localnet-proxyfarm-console:8901`.
- API domain `proxyfarm-api.nl.{{ infra_domain_base }}`:
  - HTTP→HTTPS redirect;
  - HTTPS router through valid cert resolver;
  - no Authelia middleware because machine clients use upstream key auth;
  - backend `localnet-proxyfarm-api:8899`.
- Add proxyfarm defaults to `proxy_traefik_windows/defaults/main.yml`,
  following the ACRM split-domain pattern.
- Register render tasks, network connect tasks, copy/deploy tasks, and any
  cert SAN/domain list additions in the existing Windows Traefik role.
- Add Cloudflare DNS records for both domains in
  `configure-cloudflare-dns.yml` following the existing nl tailnet CNAME/A
  record security pattern. Do not use a forbidden CNAME-to-tailnet pattern if
  current comments prohibit it; copy the current accepted exact pattern.
- Keep all values variable-driven.

## Definition of Done

- Both routers render valid Traefik YAML.
- Authelia protects console only, not machine API.
- DNS entries exist exactly once and follow current project security guidance.
- Windows Traefik role remains syntactically valid.
