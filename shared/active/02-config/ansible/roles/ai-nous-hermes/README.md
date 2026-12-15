# ai-nous-hermes

Installs [Nous Hermes Agent](https://github.com/NousResearch/hermes-agent) as a
user-level CLI/ACP agent on macOS and points it at the infrastructure LiteLLM
gateway (`aigate`) as an OpenAI-compatible custom endpoint.

This is **not** the existing isolation-VM `hermes-agent` container. That
container is a Docker-in-Docker/remote-terminal environment; this role manages
the Nous Research Hermes agent application.

## Current scope

- Platform: macOS only (validated target: `lzkmm2026`)
- Install owner: the host GUI/daily-use user (`macos_gui_user`, normally `micro`), not `auser`
- Upstream pin: `v1.0.3` at commit `0d1146454c1f98757ec420f14ab480c29dc8367e`
- Installer pin: SHA256 `834210f073bf44b46d7831cb909287a5582de9dcad322c76e8fd7a70339faa39`
- Memory layer: built-in local Hermes memory only; external memory integration is intentionally deferred

## What the role does

1. Downloads the upstream `scripts/install.sh` from the exact pinned commit and verifies its SHA256.
2. Runs the installer non-interactively as the target user with the pinned commit.
3. Skips the computer-use driver by default and explicitly declines the background gateway service by default.
4. Installs browser automation support by default (`nous_hermes_skip_browser: false`).
5. Provisions or updates a scoped LiteLLM virtual key through the LiteLLM admin API, using the vaulted master key only on the Ansible control machine.
6. Writes an Ansible-managed `~/.hermes/config.yaml` with:
   - `model.provider: custom`
   - `model.default: auto`
   - `model.base_url: https://<infra_domain_ai_litellm_api>/v1`
   - `model.key_env: HERMES_MODEL_API_KEY`
7. Ensures `HERMES_MODEL_API_KEY` exists in `~/.hermes/.env` without printing or logging the secret.
8. Verifies the launcher, rendered config, dotenv entry, and LiteLLM `/v1/models` reachability.

## Required vault variable

Use a dedicated **per-host** LiteLLM key. Do not use the LiteLLM master key
and do not reuse the synthetic probe key.

For `lzkmm2026`, the expected vault variable is:

```yaml
vault_nous_hermes_litellm_api_key_lzkmm2026: "sk-<generated-random-token>"
```

Generate suitable key material locally, then add it through the normal vault
handoff flow:

```bash
printf 'sk-%s\n' "$(openssl rand -hex 24)"
scripts/edit-vault.sh
```

The role passes this value to LiteLLM `/key/generate` as the desired virtual
key token, then writes the same value to the target user's `~/.hermes/.env`.
Because the value is vaulted, rebuilding a host does not depend on recovering
a randomly generated key from the old host.

The generated LiteLLM key is scoped by default to:

- `models: ["auto"]`
- `max_budget: 50`
- `budget_duration: 1mo`
- alias: `nous-hermes-<inventory_hostname>`

Override `nous_hermes_litellm_models`, `nous_hermes_litellm_max_budget`, or
`nous_hermes_litellm_budget_duration` in client host/group vars when needed.

## Host opt-in

The role is disabled by default. Client inventory host vars must contain at
least:

```yaml
nous_hermes_enabled: true
nous_hermes_litellm_api_key: "{{ vault_nous_hermes_litellm_api_key_lzkmm2026 | default('') }}"
```

The fallback empty string keeps syntax checks usable before the secret is
added. Both check-mode and real deployment input validation require the vault
variable to be populated, because an empty key would otherwise fail later in a
less obvious way.

## Deployment

```bash
ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/macos-hosts.yml \
  shared/active/02-config/ansible/playbooks/deploy-nous-hermes.yml \
  --vault-password-file ~/.ansible/vault_password
```

Dry run:

```bash
ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/macos-hosts.yml \
  shared/active/02-config/ansible/playbooks/deploy-nous-hermes.yml \
  --check --diff \
  --vault-password-file ~/.ansible/vault_password
```

Read-only post-deployment validation:

```bash
ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/macos-hosts.yml \
  shared/active/02-config/ansible/playbooks/validate-nous-hermes.yml \
  --vault-password-file ~/.ansible/vault_password
```

## Important operational notes

- `config.yaml` is intentionally Ansible-managed. Local manual edits are overwritten; change role/host variables instead.
- `.env` is **not** wholesale managed. The role only ensures the `HERMES_MODEL_API_KEY=` line, preserving other secrets Hermes or plugins may add later.
- Hermes memory remains local to each host under `~/.hermes/memories/`; do not synchronize one Hermes home across machines.
- The background gateway service is not installed by default. Set `nous_hermes_install_gateway_service: true` only if routines/messaging need Hermes running when no user session is active.
- Browser automation is installed by default. Set `nous_hermes_skip_browser: true` for a smaller install.
- Computer-use is skipped by default because GUI control is high-impact. Set `nous_hermes_skip_computer_use: false` only after deciding on the isolation/approval model.
