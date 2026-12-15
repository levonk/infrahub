# docker-insecure-registry

Merges HTTP `host:port` registry endpoints into Docker daemon `insecure-registries` while preserving all other `daemon.json` keys. The role intentionally does not install Docker or impose the broader `docker-engine` daemon policy, so it is safe for hosts whose Docker installation predates Ansible management.

Set `docker_insecure_registry_endpoints` to a list of registry endpoints. The Docker service restarts only when the registry list changes.
