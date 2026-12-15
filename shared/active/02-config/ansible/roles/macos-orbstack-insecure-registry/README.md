# macos-orbstack-insecure-registry

Merges HTTP `host:port` registry endpoints into the interactive macOS user's
OrbStack engine configuration at `~/.orbstack/config/docker.json`, preserving
all unrelated keys. The role restarts only the OrbStack Docker engine, and only
when the merged insecure-registry list changes.

The role auto-detects Apple Container versus OrbStack using the same policy as
`configure-macos-host.yml` and skips itself on Apple Container hosts. Override
`macos_orbstack_service_user` when the GUI user cannot be inferred from
`macos_gui_user` or `/dev/console`.
