# LAN Container Image Distribution

> **Purpose**: Keep bulk container-image pulls on the fast local network instead
> of pulling them through the relayed tailnet path to the OCI registry.
>
> **Canonical registry**: `oci-cloud-server` (`100.90.22.85:5000`)
> **LAN satellite registry**: `dtop202311` (`100.81.103.34:5000`)

## Design

The fleet keeps the existing OCI registry as the canonical image store and adds
a real Docker distribution registry on `dtop202311` as a LAN satellite. This is
an explicit two-registry design, not a dockerd `registry-mirrors` configuration:
Docker mirrors apply only to Docker Hub image references and do not transparently
intercept private-registry-qualified references such as
`100.90.22.85:5000/localnet-base-nix-sidecar:latest`.

### Storage placement rule

The owner's placement rule is authoritative: `lzkmm2026` and `kckinai` must
never host transient-path local network services such as registries, mirrors,
or caches. Machines with onboard, integrated, or otherwise not easily
replaceable storage — including flash/digital disk — are excluded; only hosts
with spinning, replaceable disks are acceptable. On the current levonk LAN,
`dtop202311` is the only approved host. Very old end-of-life machines with
spinning disks may be exceptions only with explicit owner approval.

That rule overrides the normal instinct to choose the most server-like or
always-on Linux machine. `kckinai` may consume the registry, but it must not
host it. `dtop202311` is always on, is the primary Windows Docker consumer, is
on the same fast `192.168.12.x` LAN as the macOS Docker consumers, and already
hosts high-churn infrastructure storage on the approved disk.

### Windows Docker Desktop networking

Docker Desktop's host port forwarding does not make per-interface publishing as
portable as native Linux dockerd publishing. The registry therefore uses
Docker Desktop's normal broad container port publish. Clients still use the
stable tailnet endpoint (`100.81.103.34:5000`); Tailscale encrypts that traffic
and normally negotiates the direct LAN datapath between nearby peers. The
registry API is plain HTTP and, because of the broad publish, is also reachable
from the trusted physical LAN interface; do not store secrets in image layers.
If tailnet-only exposure becomes a hard requirement, add an explicit Windows
firewall or Tailscale serve layer as a separately validated design change.

### Relationship to the existing Nix cache chain

`dtop202311` already runs the Nix cache chain (`harmonia`, `ncro`, and `ncps`).
Those services cache and serve Nix store paths; they are not OCI/Docker
registries and cannot serve image manifests or blobs to dockerd. They therefore
do not remove the need for this Docker distribution registry. They may reduce
Nix store hydration cost inside the Nix sidecar, and a future thinner sidecar
image could take advantage of that, but redesigning the sidecar image format is
not required for the minimum viable LAN image-distribution path. Co-location is
still appropriate because both roles are high-churn cache storage and both now
live on the owner-approved replaceable-disk host.

## Image flow

1. `scripts/build-and-push-images.sh` builds each image on the control machine.
2. The same buildx invocation tags the result for the canonical OCI registry
   and every reachable mirror registry. Both registries therefore receive the
   same multi-arch manifest in one push operation.
3. `LAN_REGISTRY` defaults to `100.81.103.34:5000`. Override it when needed,
   set `MIRROR_REGISTRIES` to additional space/comma-separated endpoints, or set
   `MIRROR_REGISTRIES=off` to disable mirror pushes.
4. If a mirror is unreachable, the script warns and pushes only to the canonical
   registry. Use `MIRROR_REQUIRED=1` when the LAN copy is mandatory.
5. Inventory selects the pull-side registry by host group:
   - `windows_docker_hosts`, `macos_hosts`, and `localnet_hosts` set
     `local_registry` to the LAN endpoint.
   - cloud and isolation hosts leave `local_registry` unset, so role defaults
     fall back to `infra_registry` (the OCI endpoint).

The first run after the LAN registry is deployed may rebuild from cache even
when the canonical image is already fresh. That is intentional: the script
notices that the mirror is missing the canonical digest and repushes one
identical manifest to both registries.

## Initial deployment

Do not run these steps as part of a normal code-change validation; they mutate
hosts. Run them only during an approved deployment window.

```bash
cd ~/p/gh/levonk/infrahub
source scripts/ensure-env.sh

# 1. Deploy the satellite registry container on dtop202311.
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/deploy-lan-registry.yml \
  --vault-password-file ~/.ansible/vault_password

# 2. Refresh Docker Desktop's insecure-registries setting on dtop202311.
#    windows_registry_url now resolves to the LAN endpoint. This restarts
#    Docker Desktop if the daemon.json content changes.
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/bootstrap-windows-docker-host.yml \
  --vault-password-file ~/.ansible/vault_password \
  --tags registry

# 3. Trust both HTTP endpoints in the GUI user's OrbStack configuration on
#    macOS Docker consumers. The role preserves unrelated docker.json keys,
#    restarts only the OrbStack Docker engine when the list changes, and skips
#    Apple Container hosts automatically.
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/macos-hosts.yml \
  shared/active/02-config/ansible/playbooks/configure-macos-orbstack-registry.yml \
  --vault-password-file ~/.ansible/vault_password

# 4. Populate the LAN registry. Start with the large nix-sidecar image, then
#    run without an image argument to synchronize every locally built image.
MIRROR_REQUIRED=1 devbox run -- scripts/build-and-push-images.sh localnet-base-nix-sidecar
MIRROR_REQUIRED=1 devbox run -- scripts/build-and-push-images.sh

# 5. Verify the registry API and catalog from the control machine.
curl -fsS http://100.81.103.34:5000/v2/
curl -fsS http://100.81.103.34:5000/v2/_catalog
```

The just recipe for step 1 is also available:

```bash
devbox run -- just --justfile levonk/justfile levonk-deploy-lan-registry
```

## Normal operations

Build exactly as before. The mirror push is automatic while the LAN registry is
reachable:

```bash
devbox run -- scripts/build-and-push-images.sh localnet-base-nix-sidecar
```

For deployment-critical synchronization, require the mirror:

```bash
MIRROR_REQUIRED=1 devbox run -- scripts/build-and-push-images.sh localnet-base-nix-sidecar
```

Then deploy the consuming service normally. For example:

```bash
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/deploy-nix-sidecar.yml \
  --vault-password-file ~/.ansible/vault_password
```

If `dtop202311` or its registry container is unavailable, either fix the
registry first or override the pull registry for the affected deployment
explicitly, accepting the slow OCI path:

```bash
devbox run -- ansible-playbook \
  -i levonk/active/02-config/ansible/inventories/windows-docker.yml \
  shared/active/02-config/ansible/playbooks/deploy-nix-sidecar.yml \
  --vault-password-file ~/.ansible/vault_password \
  -e local_registry=100.90.22.85:5000
```

## Emergency side-load fallback

Use this only when both registries are unreachable or a host cannot pull an
urgently required image. It bypasses registry distribution but is useful for a
single-host rescue. The example targets `dtop202311` through the SSH Docker
endpoint already used by Windows deployments.

### If the image already exists locally on the control machine

```bash
IMAGE=100.90.22.85:5000/localnet-base-nix-sidecar:latest
DOCKER_HOST=ssh://ansible@dtop202311.tale-grouper.ts.net

docker save "$IMAGE" | docker -H "$DOCKER_HOST" load
```

### If the image is not local

Build a single-architecture local copy on the control machine, then side-load
it. Adjust the Dockerfile/context for the image being rescued; this example is
the nix-sidecar image:

```bash
CTX=shared/active/03-container/services/base/nix-sidecar
IMAGE=localnet-base-nix-sidecar:emergency
DOCKER_HOST=ssh://ansible@dtop202311.tale-grouper.ts.net

docker buildx build \
  --platform linux/amd64 \
  --load \
  -t "$IMAGE" \
  -f "$CTX/Dockerfile.nix-sidecar" \
  "$CTX"

docker save "$IMAGE" | docker -H "$DOCKER_HOST" load
```

After loading, either retag the image on the target to the exact name Ansible
expects or run the deployment with an image-name override. Prefer restoring
registry distribution as soon as practical; side-loaded images are not mirrored
to other hosts and can drift from the fleet manifest.

## Troubleshooting

- **`curl http://100.81.103.34:5000/v2/` fails**: check the `local-registry`
  container on dtop202311 and confirm the published port is healthy.
- **Windows pull still uses `100.90.22.85:5000`**: confirm the deployment is
  using inventory from the merged `levonk` submodule and that the role consumes
  `local_registry` rather than a hardcoded endpoint.
- **Docker says the registry is insecure/HTTP**: refresh the Windows bootstrap
  registry tag above for `dtop202311`. The bootstrap writes the interactive
  Docker Desktop user's `C:\Users\<user>\.docker\daemon.json` and uses the
  Docker Desktop CLI (`docker desktop restart`, available in current Docker
  Desktop versions) when the content changes. If an older installation lacks
  that CLI, restart Docker Desktop manually in the interactive session. The
  OrbStack playbook writes the interactive macOS user's
  `~/.orbstack/config/docker.json`, and the Podman deployment playbooks write
  both endpoints for Linux/Podman consumers.
- **Build warns that the mirror is unreachable**: the canonical push still
  succeeds, but LAN hosts will not benefit. Deploy/repair the LAN registry and
  rerun the build with `MIRROR_REQUIRED=1`.
- **OrbStack buildx still attempts HTTPS**: regular `docker push/pull` uses the
  engine's insecure-registry list, but a separate docker-container BuildKit
  builder may not inherit it. Configure the endpoints in that builder's
  `buildkitd.toml` (or recreate the builder after adding a default config under
  `~/.docker/buildx/`); Docker Desktop normally forwards the engine setting.
  Apple Container is not a Docker Engine API runtime and is intentionally
  skipped by container-management playbooks.
