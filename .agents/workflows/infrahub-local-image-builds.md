---
workflow: "Local Image Build Lane"
slug: "infrahub-local-image-builds"
description: "Implementation lane for auditing, rebuilding, publishing, and verifying locally built Docker images. Covers dependency ordering, cache invalidation, local registry publication, and embedded package freshness. This is not a standalone fleet-update entrypoint; run it under infrahub-fleet-update."
use: "Use when a running container uses a localnet-* image, an image from the local registry, a Dockerfile in this repository, or when software inside a locally built image is obsolete even though no upstream image tag exists."
date:
  created: "2026-12-06"
  updated: "2026-12-06"
  last-used: "2026-12-06"
see-also:
  - file: "infrahub-fleet-update.md"
    relationship: "orchestrator"
    description: "Primary fleet-update workflow. Owns audit scope, user confirmation, canonical merge gate, deployment order, and final reporting."
  - file: "infrahub-update-all.md"
    relationship: "sibling-lane"
    description: "Upstream container image lane. Locally built images are intentionally not ordinary upstream pulls."
---

# Workflow: Local Image Build Lane

Audit and refresh locally built images. This lane closes the gap where a
container is healthy but the software compiled or installed inside its image is
obsolete.

Examples:

- `localnet-proxy-tor` — Tor daemon installed with `apk add tor`;
- `localnet-dns-*` — DNS services built on local base images;
- `localnet-base-alpine` — shared base image that controls distro package age
  for many dependents.

This lane is not a separate fleet workflow. The canonical merge gate,
deployment order, and final reporting belong to `infrahub-fleet-update.md`.

## Core Principle

A locally built image is fresh only when all of these are true:

1. its Dockerfile/context is current;
2. its base image is current enough to provide required packages;
3. package installation layers actually reran;
4. the resulting image was pushed to the local registry for every required
   architecture;
5. target containers were recreated from the new image;
6. the running binary/application version is the expected version.

Container health is not evidence of package freshness.

## Why Context Hashes Are Not Enough

`scripts/build-and-push-images.sh` uses a context hash to avoid unnecessary
rebuilds. That optimization is useful, but it cannot detect these cases:

- Alpine/Debian package repositories published a newer package while the
  Dockerfile did not change;
- an upstream base image tag was republished;
- a prior build reused a cached `RUN apk add ...` or `RUN apt-get install ...`
  layer;
- the local base image was rebuilt, but the dependent image reused an old
  dependency layer;
- a vendor declares the embedded application version obsolete.

Therefore:

- **context-hash fresh != package fresh**;
- **`--force` != buildx no-cache**;
- **pulling `:latest` on a target != rebuilding `:latest` in the registry**.

## Audit Procedure

### 1. Enumerate pipeline images

```bash
scripts/build-and-push-images.sh --list
```

Map each image to its Dockerfile and context from the `IMAGES` array in
`scripts/build-and-push-images.sh`.

### 2. Build the local dependency graph

Scan Dockerfiles for local base references:

```bash
rg -n '^FROM\s+localnet-base-' shared/active/03-container/services
```

Base images must be built before dependents. Example:

```text
localnet-base-alpine
  └─ localnet-proxy-tor
```

### 3. Compare registry and running state

For each locally built image, record:

- image name and tag;
- registry manifest availability;
- supported platforms;
- running container names and hosts;
- running image digest/ID;
- image creation date where available;
- deployed binary/application version where available.

Do not expose secret environment variables while inspecting containers.

### 4. Audit embedded package freshness

For services with known upstream version requirements, compare the running
version with vendor or distribution package versions. Examples:

```bash
docker exec tor-exit tor --version
```

On remote or Windows Docker hosts, use the same Docker connection pattern as
the owning Ansible role, or encode the check in a validation playbook. Keep the
check read-only.

If the base distro cannot provide the needed version, treat this as a source
change, not a cache problem. Example: if Alpine 3.20 provides Tor `0.4.9.11`
and the required Tor version is `0.4.9.18`, update the base image to a suitable
Alpine branch before rebuilding.

### 5. Classify findings

| Classification | Meaning | Action |
|---|---|---|
| Fresh | Correct version and current enough build inputs | No action |
| Context stale | Repo Dockerfile/context changed since last push | Normal rebuild |
| Registry missing | No suitable manifest in local registry | Build and push |
| Base stale | Base distro/image cannot provide required package versions | Edit Dockerfile/base first |
| Cache stale | Inputs changed externally despite unchanged context | Forced cache-busting rebuild |
| Deploy stale | Registry is fresh but running container uses old image | Redeploy/recreate container |
| Unknown | Cannot map running image to build pipeline | Report unmanaged asset |

## Rebuild Procedure

### 1. Make source changes first

If a Dockerfile or build script must change, edit it in the appropriate repo:

- shared files in the infrahub parent;
- client-specific files in the client submodule.

Do not publish the resulting image until the fleet workflow's Canonical Merge
Gate has completed.

### 2. Validate without publishing

At minimum:

```bash
bash -n scripts/build-and-push-images.sh
scripts/build-and-push-images.sh --list
```

When practical, perform a local/non-pushing build or use a non-mutable test
tag. Do not overwrite shared `:latest` during pre-merge validation.

### 3. Publish only after canonical merge

The shared local registry is a production input. Pushing mutable tags is
deployment-adjacent because targets may pull those tags on the next recreation.

After the Canonical Merge Gate:

```bash
scripts/build-and-push-images.sh \
  --force --pull --no-cache --with-deps \
  <image> [<image>...]
```

For all images:

```bash
scripts/build-and-push-images.sh \
  --force --pull --no-cache --with-deps --all
```

Flag meanings:

| Flag | Effect | Why it matters |
|---|---|---|
| `--force` | Ignores the repo context-hash cache | Ensures the script attempts the build |
| `--pull` | Passes `--pull` to buildx | Refreshes mutable upstream/base tags |
| `--no-cache` | Passes `--no-cache` to buildx | Reruns package-install layers |
| `--with-deps` | Builds local base images first | Prevents dependents from using stale local bases |

For a normal source-only change where reproducibility matters more than package
refresh, the caller may omit `--no-cache`, but security/package refreshes should
use it unless there is a documented reason not to.

## Verification Procedure

After publication and redeployment, verify both image and application state:

1. Registry manifest exists for required platforms.
2. Running container image digest/ID changed when expected.
3. Container is healthy.
4. Application version is correct.
5. Service-specific validation playbook passes.

Tor example:

```bash
docker exec tor-exit tor --version
```

The result must be compared with the Tor directory authorities' recommended
versions or another explicitly recorded target version. A healthy container
running an obsolete Tor version is still a failed update.

## Tor Case Study

The Windows `tor-exit` failure mode this lane is designed to catch:

1. `tor-exit` uses a local registry image derived from `localnet-proxy-tor`.
2. `localnet-proxy-tor` installs Tor using Alpine's package manager during
   image build.
3. The base image was pinned to Alpine 3.20.
4. Alpine 3.20 provides Tor `0.4.9.11`.
5. Tor directory authorities recommended `0.4.9.15` through `0.4.9.18`.
6. Host package updates cannot affect the already-built container image.
7. Pulling the local `:latest` image cannot help if the registry still holds an
   old build.
8. Rebuilding without changing the Alpine branch cannot produce `0.4.9.18`.
9. Rebuilding with cache reuse may still keep the old `apk add tor` layer.

Correct resolution order:

1. update the base image branch/package source if necessary;
2. merge source changes through the canonical PR gate;
3. refresh local master/submodules;
4. rebuild base and dependent image with `--force --pull --no-cache --with-deps`;
5. deploy the Windows exit-node playbook;
6. verify `tor --version` inside the recreated container.

## Do Not

- Do not treat locally built images as upstream images.
- Do not skip them because they cannot be updated by editing a tag variable.
- Do not assume a context-hash match means distro packages are current.
- Do not assume `--force` disables buildx layer caching.
- Do not publish shared `:latest` tags before the canonical merge gate.
- Do not verify only container health; verify the application version.
