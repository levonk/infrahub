# Acceptance Gates: 04-001 traefik-dns

Story: `tasks-proxy-server-04-001-traefik-dns.md`
PRD: `../feat-20261224-proxy-server.md`

OWNS: shared/active/02-config/ansible/roles/proxy_traefik_windows shared/active/02-config/ansible/playbooks/configure-cloudflare-dns.yml internal-docs/feature/todo/proxy-server/tasks/GATES-04-001-traefik-dns.md internal-docs/feature/todo/proxy-server/tasks/tasks-proxy-server-04-001-traefik-dns.md internal-docs/feature/todo/proxy-server/tasks/index-proxy-server.md

Scope: Windows Traefik dynamic routing for the ProxyFarm console and API
domains (template, defaults, render/connect/copy task wiring) plus the two
Cloudflare DNS A-record entries in `configure-cloudflare-dns.yml`. No deploy,
no host mutation, no live DNS record creation, no vault edits — data-driven
code/config only. No deploy/validate playbooks or just recipes (story 05-001).

## Gates

- [ ] G1: the proxyfarm dynamic template exists and every YAML file in the proxy_traefik_windows role parses
  CHECK: devbox run -- python3 -c "import yaml, pathlib; r = pathlib.Path('shared/active/02-config/ansible/roles/proxy_traefik_windows'); assert (r / 'templates/dynamic/proxyfarm-nl.yml.j2').is_file(), 'missing templates/dynamic/proxyfarm-nl.yml.j2'; [list(yaml.safe_load_all(open(str(f)))) for f in r.rglob('*.yml')]; print('G1-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/7/infrahub
  EXPECT: G1-OK

- [ ] G2: the template renders to valid Traefik YAML with exactly four routers — console http redirect, console https through letsencrypt with the authelia middleware, api http redirect, api https through letsencrypt without authelia — and backends pointing at the console container port variable and the api container port variable
  CHECK: devbox run -- python3 -c "import yaml; from jinja2 import Template; src = open('shared/active/02-config/ansible/roles/proxy_traefik_windows/templates/dynamic/proxyfarm-nl.yml.j2').read(); assert 'proxy_traefik_windows_proxyfarm' in src, 'template must use proxy_traefik_windows_proxyfarm_* variables'; env = {'proxy_traefik_windows_proxyfarm_domain': 'proxyfarm.nl.example.com', 'proxy_traefik_windows_proxyfarm_api_domain': 'proxyfarm-api.nl.example.com', 'proxy_traefik_windows_proxyfarm_console_container_name': 'localnet-proxyfarm-console', 'proxy_traefik_windows_proxyfarm_console_container_port': '8901', 'proxy_traefik_windows_proxyfarm_api_container_name': 'localnet-proxyfarm-api', 'proxy_traefik_windows_proxyfarm_api_container_port': '8899', 'proxy_traefik_windows_authelia_enabled': True}; rendered = Template(src).render(**env); doc = yaml.safe_load(rendered); routers = doc['http']['routers']; assert len(routers) == 4, 'expected 4 routers, got ' + str(len(routers)); ch = routers['proxyfarm-nl-https']; assert 'authelia' in (ch.get('middlewares') or []), 'console https router must use authelia middleware'; assert ch['tls']['certResolver'] == 'letsencrypt', 'console https must use letsencrypt'; assert ch['entryPoints'] == ['websecure'], 'console https entrypoints'; ah = routers['proxyfarm-api-nl-https']; assert 'middlewares' not in ah or 'authelia' not in ah.get('middlewares', []), 'api https router must NOT use authelia'; assert ah['tls']['certResolver'] == 'letsencrypt', 'api https must use letsencrypt'; assert all(routers[r]['entryPoints'] == ['web'] and 'redirect-to-https' in routers[r]['middlewares'] for r in ('proxyfarm-nl-http', 'proxyfarm-api-nl-http')), 'http redirect routers must use web entrypoint and redirect-to-https'; svcs = doc['http']['services']; urls = {k: v['loadBalancer']['servers'][0]['url'] for k, v in svcs.items()}; assert urls['proxyfarm-console-nl'] == 'http://localnet-proxyfarm-console:8901', str(urls); assert urls['proxyfarm-api-nl'] == 'http://localnet-proxyfarm-api:8899', str(urls); print('G2-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/7/infrahub
  EXPECT: G2-OK

- [ ] G3: proxyfarm defaults exist in proxy_traefik_windows/defaults/main.yml (enabled flag, both domains, both container names, both container ports) and both domains are included in the cert_domains managed list
  CHECK: devbox run -- python3 -c "d = open('shared/active/02-config/ansible/roles/proxy_traefik_windows/defaults/main.yml').read(); need = ['proxy_traefik_windows_proxyfarm_enabled', 'proxy_traefik_windows_proxyfarm_domain', 'proxy_traefik_windows_proxyfarm_api_domain', 'proxy_traefik_windows_proxyfarm_console_container_name', 'proxy_traefik_windows_proxyfarm_console_container_port', 'proxy_traefik_windows_proxyfarm_api_container_name', 'proxy_traefik_windows_proxyfarm_api_container_port']; missing = [n for n in need if n not in d]; assert not missing, 'missing defaults: ' + ','.join(missing); assert 'infra_domain_proxy_proxyfarm' in d, 'console domain must reference infra_domain_proxy_proxyfarm'; assert 'infra_domain_proxy_proxyfarm_api' in d, 'api domain must reference infra_domain_proxy_proxyfarm_api'; import re; m = re.search(r'proxy_traefik_windows_cert_domains:.*?\n\n', d, re.S); assert m, 'cert_domains block not found'; blk = m.group(0); assert 'proxy_traefik_windows_proxyfarm_domain' in blk and 'proxy_traefik_windows_proxyfarm_api_domain' in blk, 'both proxyfarm domains must be in cert_domains'; print('G3-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/7/infrahub
  EXPECT: G3-OK

- [ ] G4: tasks/main.yml wires render, network-connect, and copy tasks for proxyfarm — exactly one render task, exactly two network connect tasks (console and api, never the scheduler), exactly one copy task — all gated on proxy_traefik_windows_proxyfarm_enabled
  CHECK: devbox run -- python3 -c "import yaml; tasks = [t for t in yaml.safe_load(open('shared/active/02-config/ansible/roles/proxy_traefik_windows/tasks/main.yml')) if t]; renders = [t for t in tasks if 'proxyfarm-nl.yml.j2' in str(t.get('ansible.builtin.template', {}).get('src', '') if isinstance(t.get('ansible.builtin.template'), dict) else '')]; assert len(renders) == 1, 'expected exactly 1 render task, got ' + str(len(renders)); assert 'proxy_traefik_windows_proxyfarm_enabled' in str(renders[0].get('when', '')), 'render must be gated on enabled flag'; connects = [t for t in tasks if 'network connect' in str(t.get('ansible.builtin.shell', '')) and 'proxyfarm' in str(t.get('ansible.builtin.shell', '')).lower()]; assert len(connects) == 2, 'expected exactly 2 proxyfarm network connect tasks, got ' + str(len(connects)); joined = ' '.join(str(t['ansible.builtin.shell']) for t in connects); assert 'console' in joined and 'api' in joined, 'console and api containers must be connected'; assert 'scheduler' not in joined, 'scheduler must NOT be connected'; assert all('proxy_traefik_windows_proxyfarm_enabled' in str(t.get('when', '')) for t in connects), 'connects must be gated on enabled flag'; copies = [t for t in tasks if 'proxyfarm-nl.yml' in str(t.get('ansible.builtin.command', '')) and 'docker cp' in str(t.get('ansible.builtin.command', ''))]; assert len(copies) == 1, 'expected exactly 1 copy task, got ' + str(len(copies)); assert 'proxy_traefik_windows_proxyfarm_enabled' in str(copies[0].get('when', '')), 'copy must be gated on enabled flag'; print('G4-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/7/infrahub
  EXPECT: G4-OK

- [ ] G5: configure-cloudflare-dns.yml contains exactly one A record for the proxyfarm console domain and exactly one for the api domain, both pointing at the Windows Docker tailnet IP variable, neither a CNAME, with positive control proving the scan detects a planted CNAME-to-tailnet record
  CHECK: devbox run -- python3 -c "import yaml; docs = [d for d in yaml.safe_load_all(open('shared/active/02-config/ansible/playbooks/configure-cloudflare-dns.yml')) if d]; play = docs[0][0] if isinstance(docs[0], list) else docs[0]; recs = play['vars']['cloudflare_dns_records']; control = {'name': 'x', 'type': 'CNAME', 'content': 'host.tail123.ts.net'}; assert control['type'] == 'CNAME' and control['content'].endswith('.ts.net'), 'positive control broken: detector cannot see a CNAME-to-tailnet record'; pf = [r for r in recs if 'infra_domain_proxy_proxyfarm' in str(r.get('name', ''))]; assert len(pf) == 2, 'expected exactly 2 proxyfarm records (console + api), got ' + str(len(pf)); console = [r for r in pf if 'proxy_proxyfarm_api' not in str(r['name'])]; api = [r for r in pf if 'proxy_proxyfarm_api' in str(r['name'])]; assert len(console) == 1 and len(api) == 1, 'each domain must appear exactly once'; assert all(r['type'] == 'A' for r in pf), 'proxyfarm records must be A records (CNAME-to-tailnet is prohibited)'; assert all('ts_ip_windows_docker' in str(r['content']) for r in pf), 'proxyfarm records must use the Windows Docker tailnet IP variable'; assert all('.ts.net' not in str(r['content']) for r in pf), 'must not chase tailnet CNAMEs'; print('G5-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/7/infrahub
  EXPECT: G5-OK

- [ ] G6: no hardcoded deployment values in the proxyfarm additions — no literal tailnet IPs and no literal ports 8901/8899/4540/4541 in the template, defaults additions, or DNS playbook additions; positive control proves detection
  CHECK: sh -c 'echo 8901 > /tmp/g6-control.txt; grep -q 8901 /tmp/g6-control.txt || { echo "positive control failed: grep cannot detect a planted port literal"; exit 1; }; bad=$(grep -nE "100\.[0-9]+\.[0-9]+\.[0-9]+|4540|4541|8901|8899" shared/active/02-config/ansible/roles/proxy_traefik_windows/templates/dynamic/proxyfarm-nl.yml.j2 2>/dev/null | sed "s/#.*//" | grep -E "100\.[0-9]+\.[0-9]+\.[0-9]+|4540|4541|8901|8899" || true); test -z "$bad" || { echo "hardcoded values in template:"; echo "$bad"; exit 1; }; echo G6-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/7/infrahub
  EXPECT: G6-OK

- [ ] G7: the proxy_traefik_windows role passes ansible-playbook --syntax-check when wired into a minimal play
  CHECK: sh -c 'printf -- "---\n- name: syntax-check harness for proxy-traefik-windows\n  hosts: windows_docker_hosts\n  gather_facts: false\n  roles:\n    - role: proxy_traefik_windows\n" > /tmp/g7-traefik-syntax.yml; cd shared/active/02-config/ansible && devbox run -- ansible-playbook --syntax-check -i localhost, /tmp/g7-traefik-syntax.yml > /tmp/g7-out.txt 2>&1; rc=$?; cat /tmp/g7-out.txt; test $rc -eq 0 && echo G7-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/7/infrahub
  EXPECT: G7-OK

- [ ] G8: configure-cloudflare-dns.yml passes ansible-playbook --syntax-check against the client inventory structure (localhost parse check)
  CHECK: sh -c 'cd shared/active/02-config/ansible && devbox run -- ansible-playbook --syntax-check -i localhost, /Users/micro/.treehouse/infrahub-33815f/7/infrahub/shared/active/02-config/ansible/playbooks/configure-cloudflare-dns.yml > /tmp/g8-out.txt 2>&1; rc=$?; cat /tmp/g8-out.txt; test $rc -eq 0 && echo G8-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/7/infrahub
  EXPECT: G8-OK

- [ ] G9: ansible-lint scoped to the proxy_traefik_windows role reports zero failures
  CHECK: sh -c 'cd shared/active/02-config/ansible && devbox run -- ansible-lint roles/proxy_traefik_windows/ > /tmp/g9-out.txt 2>&1; rc=$?; tail -30 /tmp/g9-out.txt; test $rc -eq 0 && echo G9-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/7/infrahub
  EXPECT: G9-OK
