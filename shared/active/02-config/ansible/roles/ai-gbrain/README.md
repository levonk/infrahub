# ai-gbrain — Markdown-native memory MCP

Deploys [gbrain](https://github.com/garrytan/gbrain) as a self-hosted OAuth remote MCP server backed by a dedicated PostgreSQL container. The levonk deployment is hosted on `oci-cloud-server` in the `cno` region and exposed through Traefik at `gbrain.cno.levonk.com`.

## Architecture

- **Application**: `localnet-ai-gbrain`, locally built from a pinned upstream gbrain commit and pushed to the local registry before deployment.
- **Database**: dedicated `postgres:15-alpine` container named `localnet-ai-gbrain-postgres`.
- **Network isolation**: PostgreSQL is attached only to the dedicated `gbrain-network`; it publishes no host port. Only the gbrain container joins that network. gbrain also joins `traefik-network` for HTTPS routing.
- **Public endpoint**: `https://gbrain.cno.levonk.com/mcp`.
- **Direct tailnet endpoint**: `http://<cloud-server-tailscale-ip>:3138/mcp` for clients that explicitly use host-published access.
- **Admin UI**: `https://gbrain.cno.levonk.com/admin`.

## Authentication and Traefik routing

The Traefik dynamic template is `roles/proxy-traefik/templates/dynamic/gbrain-cno.yml.j2`.

Public gbrain-authenticated paths:

- `/mcp`
- `/health`
- `/.well-known/*`
- `/authorize`
- `/token`
- `/register`
- `/revoke`

Every other path, including `/admin`, goes through Authelia first. gbrain still requires its own owner/admin login after Authelia; Authelia is defense-in-depth rather than a replacement for gbrain authorization.

## Secrets

Secrets must be added to the client vault through `scripts/edit-vault.sh`; never put them in `shared/` or plaintext host/group vars.

Required keys:

- `vault_gbrain_postgres_admin_password` — PostgreSQL bootstrap superuser password, at least 24 alphanumeric characters. This is used only by the database container and short-lived bootstrap container.
- `vault_gbrain_postgres_password` — least-privilege `gbrain` database role password, at least 24 alphanumeric characters.
- `vault_gbrain_admin_bootstrap_token` — gbrain owner bootstrap token, at least 32 characters matching `[A-Za-z0-9_-]+`.

Generate values locally without printing them into persistent files, then add the YAML lines in the interactive vault editor. Do not print the secret values in chat or logs after they are added.

## Monitoring

- The container has a Docker healthcheck against `/health`.
- The service catalog entry is `gbrain Memory MCP (cno)` in `shared/active/02-config/ansible/infrastructure/services.yml`.
- Blackbox probing uses the container name on `traefik-network` because the host-published port is bound only to the host's Tailscale IP.
- gbrain exposes `/metrics`, but upstream protects it with admin authentication. The catalog currently sets `metrics_path: null` rather than scraping an authenticated endpoint with a long-lived admin credential.
- Alert labels classify the service as `pipeline=ai`, `stage=memory`, `service=gbrain`; PostgreSQL is classified separately as `service=gbrain-postgres`.

## Backup and restore verification

PostgreSQL data is stateful and must not be treated as backed up merely because it lives in a Docker volume. The levonk `restoredrill_databases` entry named `gbrain` dumps and restore-tests the database container. The restore drill intentionally uses `min_tables: 1` because a brand-new brain may contain schema migration tables before user memories arrive.

The gbrain data volume contains `GBRAIN_HOME` configuration, host identity, writer-coordination state, and operational metadata. It is small but stateful; disaster recovery should restore both the PostgreSQL dump and the Docker volume contents when a full point-in-time recovery is required.

## Deployment

Build locally and push to the registry from the control machine:

```bash
scripts/build-and-push-images.sh --with-deps localnet-ai-gbrain
```

Deploy through Ansible only:

```bash
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-gbrain.yml \
  --vault-password-file ~/.ansible/vault_password
```

The playbook configures the Cloudflare A record, creates the isolated network and volumes, starts PostgreSQL, bootstraps the least-privilege database role/database, pulls the image, starts gbrain, deploys the Traefik dynamic route, and verifies `/health`, `/mcp`, and `/.well-known/gbrain` through HTTPS.

## Verification

Expected unauthenticated behavior after deployment:

```bash
curl -i https://gbrain.cno.levonk.com/health
curl -i https://gbrain.cno.levonk.com/mcp
curl -s https://gbrain.cno.levonk.com/.well-known/gbrain
```

- `/health` returns `200` when the brain is available.
- `GET /mcp` returns `405` because MCP uses POST/DELETE; the 405 proves the route exists without requiring a client credential.
- `/.well-known/gbrain` returns the public discovery document.

Do not redeem owner magic-login links as a verification shortcut; they are single-use credentials intended only for the owner.
