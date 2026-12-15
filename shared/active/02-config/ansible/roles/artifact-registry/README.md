# artifact-registry

Deploys a [Docker distribution registry](https://github.com/distribution/distribution)
on a Linux Docker host or Windows Docker Desktop with `community.docker` modules.
Windows Docker Desktop execution is delegated to the controller and connects to
the daemon over the inventory SSH Docker endpoint.

The role is intentionally deployment-location agnostic:

- `deploy-local-registry.yml` uses it for the canonical cloud registry.
- `deploy-lan-registry.yml` uses it for a LAN-local satellite registry.

Client inventory controls the bind address and advertised endpoint. Linux LAN
deployments may bind the registry to the host's tailnet IP. Windows Docker
Desktop deployments normally leave the bind empty because per-interface port
forwarding is not portable there; clients still use the stable tailnet endpoint
and Tailscale normally uses the direct LAN path between neighboring hosts.
Only hosts approved for transient-path storage services may run a LAN registry
(see the owner placement rule in the repository-root `AGENTS.md`).

## Important variables

| Variable | Default | Purpose |
|---|---|---|
| `artifact_registry_container_name` | `local-registry` | Container name |
| `artifact_registry_image_name` / `_tag` | `docker.io/registry` / `3.1.1` | Registry image |
| `artifact_registry_volume` | `{{ infra_storage_registry_volume }}` | Data volume |
| `artifact_registry_host_port` | `{{ infra_port_registry_host }}` | Published host port |
| `artifact_registry_container_port` | `{{ infra_port_registry_container }}` | Container port |
| `artifact_registry_bind_ip` | `""` | Optional host bind IP; empty publishes on all interfaces |
| `artifact_registry_endpoint` | `""` | Optional advertised `host:port` endpoint |
| `artifact_registry_delegate_to` | `{{ inventory_hostname }}` | Where container modules execute |
| `artifact_registry_docker_host` | `unix:///var/run/docker.sock` | Docker API endpoint used by the modules |
| `artifact_registry_use_ssh_client` | `false` | Use system SSH for SSH Docker endpoints |


## Monitoring

The registry container declares a Docker healthcheck against `GET /v2/` and the
role verifies the same API endpoint after deployment when
`artifact_registry_verify_health` is true. The service is classified as
infrastructure (`pipeline: none`); the client service catalog entry carries the
`/v2/` health endpoint and `lan-docker-registry` alert labels so the monitoring
catalog can probe the tailnet endpoint. The registry does not expose a
Prometheus metrics endpoint in this deployment, so `metrics_path` is null.

The plain-HTTP registry must only be exposed on trusted tailnet/LAN paths.
Docker clients still need the endpoint in their daemon `insecure-registries`
configuration unless they pull through localhost. On Windows Docker Desktop a
broad publish can also expose the API on the physical LAN; that is acceptable
only for a trusted LAN service and must be reconsidered before storing secret
material in image layers.
