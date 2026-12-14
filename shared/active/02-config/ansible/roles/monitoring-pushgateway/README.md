# monitoring-pushgateway

Deploys Prometheus Pushgateway as part of the existing Prometheus/Grafana/
Alertmanager observability stack. It is the batch-job collection point for
metrics that cannot be scraped directly from fleet machines, starting with the
Nix vulnix scanners.

## Model

- The container joins the monitoring/Traefik Docker network so Prometheus can
  scrape `container:9091/metrics` directly.
- The host port is bound only to the cloud host's Tailscale IP. Fleet scanners
  push tiny text-format metric payloads over the tailnet; nothing is exposed on
  the public interface.
- Metrics are persisted in a Docker volume with Pushgateway's
  `--persistence.file` so batch-job series survive container recreation.
- Scanner pushes are best-effort: a monitoring outage never changes scan exit
  status. If pushes stop, the last-run timestamp goes stale and Prometheus
  dead-man alerts fire.

## Monitoring

- Health endpoint: `/-/healthy`
- Metrics endpoint: `/metrics`
- Pipeline classification: `infra` / `monitoring`
- Dedicated alert: `PushgatewayDown` in the Prometheus infra rules
- Catalog probe: derived from `services.yml`

## Deployment

Deployed by `deploy-monitoring-stack.yml` before Prometheus so the Prometheus
scrape target is present when the monitoring configuration is rendered.
