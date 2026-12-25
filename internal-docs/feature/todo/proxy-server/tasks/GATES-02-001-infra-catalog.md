# Acceptance Gates: 02-001 infra-catalog

Story: `tasks-proxy-server-02-001-infra-catalog.md`
PRD: `../feat-20261224-proxy-server.md`

OWNS: shared/active/02-config/ansible/infrastructure/ports.yml shared/active/02-config/ansible/infrastructure/domains.yml shared/active/02-config/ansible/infrastructure/networks.yml shared/active/02-config/ansible/infrastructure/storage.yml shared/active/02-config/ansible/infrastructure/services.yml SERVICES.md levonk/SERVICES.md internal-docs/feature/todo/proxy-server/tasks/GATES-02-001-infra-catalog.md internal-docs/feature/todo/proxy-server/tasks/index-proxy-server.md

Scope: shared infrastructure schema additions for ProxyFarm (ports, domains,
network, storage, service catalog metadata) plus regenerated service catalogs.
No role, no playbook, no DNS records, no vault edits.

## Gates

- [x] G1: proxyfarm console and API port variables exist in shared ports.yml with host values 4540/4541 and container values 8901/8899
  CHECK: devbox run -- python3 -c "import yaml; d = yaml.safe_load(open('shared/active/02-config/ansible/infrastructure/ports.yml')); assert d['infra_port_proxy_proxyfarm_console_host'] == '4540'; assert d['infra_port_proxy_proxyfarm_console_container'] == '8901'; assert d['infra_port_proxy_proxyfarm_api_host'] == '4541'; assert d['infra_port_proxy_proxyfarm_api_container'] == '8899'; print('G1-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G1-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:eb9eb114982a4a46/91b

- [x] G2: host ports 4540 and 4541 do not conflict with any other allocation in shared or levonk port files
  CHECK: devbox run -- python3 -c "import yaml; shared = yaml.safe_load(open('shared/active/02-config/ansible/infrastructure/ports.yml')); client = yaml.safe_load(open('levonk/active/02-config/ansible/infrastructure/ports.yml')) or {}; own = {'infra_port_proxy_proxyfarm_console_host', 'infra_port_proxy_proxyfarm_api_host'}; conflicts = [f'{fname}:{k}={v}' for fname, data in (('shared', shared), ('levonk', client)) for k, v in (data or {}).items() if str(v) in ('4540', '4541') and k not in own]; control = [k for k, v in shared.items() if str(v) == '4539']; assert control, 'negative control failed: scan did not detect known-allocated port 4539'; assert not conflicts, 'conflicts: ' + ', '.join(conflicts); print('G2-OK control=' + control[0])"
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G2-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:32512ec8e1707399/128b

- [x] G3: proxyfarm domains and container hostnames exist in shared domains.yml
  CHECK: devbox run -- python3 -c "import yaml; d = yaml.safe_load(open('shared/active/02-config/ansible/infrastructure/domains.yml')); assert d['infra_domain_proxy_proxyfarm'] == 'proxyfarm.nl.{{ infra_domain_base }}'; assert d['infra_domain_proxy_proxyfarm_api'] == 'proxyfarm-api.nl.{{ infra_domain_base }}'; assert d['infra_hostname_proxyfarm_console'] == 'localnet-proxyfarm-console'; assert d['infra_hostname_proxyfarm_api'] == 'localnet-proxyfarm-api'; assert d['infra_hostname_proxyfarm_scheduler'] == 'localnet-proxyfarm-scheduler'; print('G3-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G3-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:1e039bae6177fd24/91b

- [x] G4: proxyfarm-network is defined in shared networks.yml
  CHECK: devbox run -- python3 -c "import yaml; d = yaml.safe_load(open('shared/active/02-config/ansible/infrastructure/networks.yml')); assert d['infra_network_proxyfarm_network_name'] == 'proxyfarm-network'; print('G4-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G4-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:7ff5557457c8fe4d/91b

- [x] G5: persistent proxyfarm data volume is defined in shared storage.yml
  CHECK: devbox run -- python3 -c "import yaml; d = yaml.safe_load(open('shared/active/02-config/ansible/infrastructure/storage.yml')); assert d['infra_storage_proxyfarm_data_volume'] == 'localnet-proxyfarm-data-volume'; print('G5-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G5-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:d43f93bf41dfb5e5/91b

- [x] G6: services.yml ProxyFarm entries have correct domain ownership, machine, source_repo, traefik flags, and primary networks (console/API on traefik-windows-network, scheduler on proxyfarm-network)
  CHECK: devbox run -- python3 -c "import yaml; d = yaml.safe_load(open('shared/active/02-config/ansible/infrastructure/services.yml')); svcs = [s for s in d['services'] if s['name'].startswith('ProxyFarm')]; assert len(svcs) == 3, 'expected exactly 3 entries'; main = next(s for s in svcs if s['name'] == 'ProxyFarm Console'); api = next(s for s in svcs if s['name'] == 'ProxyFarm API'); sched = next(s for s in svcs if s['name'] == 'ProxyFarm Scheduler'); assert main['domains'] == ['infra_domain_proxy_proxyfarm'], 'console must claim only the console domain'; assert api['domains'] == ['infra_domain_proxy_proxyfarm_api'], 'api must claim only the api domain'; assert main['machine'] == 'dtop202311' and api['machine'] == 'dtop202311'; assert main['traefik'] is True and api['traefik'] is True; assert main['network'] == 'traefik-windows-network', 'console primary network'; assert api['network'] == 'traefik-windows-network', 'api primary network'; assert sched['network'] == 'proxyfarm-network', 'scheduler network'; assert all(s.get('source_repo') == 'https://github.com/samiahraf/proxy-server' for s in svcs); assert main.get('health_endpoint'); assert 'proxyfarm-network' in main.get('notes', '') and 'proxyfarm-network' in api.get('notes', ''), 'notes must mention secondary proxyfarm-network membership'; print('G6-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G6-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:c7c18cc9945cedd6/91b

- [x] G7: all five shared infrastructure YAML files parse as valid YAML
  CHECK: devbox run -- python3 -c "import yaml; [yaml.safe_load(open(f'shared/active/02-config/ansible/infrastructure/{f}.yml')) for f in ('ports', 'domains', 'networks', 'storage', 'services')]; print('G7-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G7-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:3f0134407fa5bfcf/91b

- [x] G8: repo-root SERVICES.md regenerates via the documented just recipe, contains ProxyFarm, and the generator emits no missing-source_repo warning for ProxyFarm
  CHECK: sh -c 'echo "ProxyFarm is missing source_repo" | grep -i missing | grep -qi proxyfarm || { echo "positive control failed: detection logic cannot catch a known missing-source warning"; exit 1; }; devbox run -- just generate-service-catalog-shared >/tmp/g8-out.txt 2>&1; rc=$?; tail -5 /tmp/g8-out.txt; test $rc -eq 0 || exit 1; grep -q ProxyFarm SERVICES.md || exit 1; test -s SERVICES.md || exit 1; if grep -i missing /tmp/g8-out.txt | grep -qi proxyfarm; then exit 1; fi; echo G8-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G8-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:e5f8ccd85d9b6225/185b

- [x] G9: client catalog levonk/SERVICES.md regenerates via the documented just recipe and contains ProxyFarm
  CHECK: sh -c 'devbox run -- just generate-service-catalog >/tmp/g9-out.txt 2>&1; rc=$?; tail -5 /tmp/g9-out.txt; test $rc -eq 0 || exit 1; grep -q ProxyFarm levonk/SERVICES.md || exit 1; echo G9-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G9-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:0f6fc09fe9c9a40a/243b

- [x] G10: no hardcoded unmanaged values for proxyfarm in shared services.yml (all port/domain/network references use infra_ variables)
  CHECK: sh -c 'control=$(grep -c proxyfarm shared/active/02-config/ansible/infrastructure/services.yml); test "$control" -gt 0 || { echo "positive control failed: grep finds no proxyfarm lines at all"; exit 1; }; bad=$(grep -n proxyfarm shared/active/02-config/ansible/infrastructure/services.yml | grep -vE "infra_|localnet-proxyfarm|proxyfarm-network|proxyfarm\.nl|samiahraf|ProxyFarm|proxyfarm-api\.nl|service: \"proxyfarm" || true); test -z "$bad" || { echo "$bad"; exit 1; }; echo G10-OK control=$control'
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G10-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:ccd2a6f81b006db1/18b

- [x] G11: ProxyFarm catalog port entries have no host keys, console/API have explicit http probe overrides, and scheduler probe is skipped
  CHECK: devbox run -- python3 -c "import yaml; d = yaml.safe_load(open('shared/active/02-config/ansible/infrastructure/services.yml')); svcs = [s for s in d['services'] if s['name'].startswith('ProxyFarm')]; main = next(s for s in svcs if s['name'] == 'ProxyFarm Console'); api = next(s for s in svcs if s['name'] == 'ProxyFarm API'); sched = next(s for s in svcs if s['name'] == 'ProxyFarm Scheduler'); control = [p for s in d['services'] if s['name'] == 'ACRM Web' for p in s.get('ports', []) if 'host' in p]; assert control, 'positive control failed: scan cannot detect host keys (ACRM Web has one)'; hostkeys = [s['name'] for s in svcs for p in (s.get('ports') or []) if 'host' in p]; assert not hostkeys, 'host keys present in: ' + ','.join(hostkeys); assert main['probe']['type'] == 'http' and main['probe']['url'] == 'https://{{ infra_domain_proxy_proxyfarm }}/' and main['probe']['service'] == 'proxyfarm-console'; assert api['probe']['type'] == 'http' and api['probe']['url'] == 'https://{{ infra_domain_proxy_proxyfarm_api }}/stats' and api['probe']['service'] == 'proxyfarm-api'; assert sched['probe']['skip'] is True; print('G11-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/4/infrahub
  EXPECT: G11-OK
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/4/infrahub shell=/bin/sh fp=sha256:0dec9129fd8bc8a9/92b
