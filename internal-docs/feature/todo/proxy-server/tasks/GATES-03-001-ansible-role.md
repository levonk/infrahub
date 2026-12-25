# Acceptance Gates: 03-001 ansible-role

Story: `tasks-proxy-server-03-001-ansible-role.md`
PRD: `../feat-20261224-proxy-server.md`

OWNS: shared/active/02-config/ansible/roles/proxy-proxyfarm internal-docs/feature/todo/proxy-server/tasks/GATES-03-001-ansible-role.md internal-docs/feature/todo/proxy-server/tasks/tasks-proxy-server-03-001-ansible-role.md internal-docs/feature/todo/proxy-server/tasks/index-proxy-server.md

Scope: the `proxy-proxyfarm` Ansible role only (defaults, tasks, handlers,
meta, README) deploying console/API/scheduler containers on dtop202311 via the
established ssh-tunneled Docker CLI pattern. No Traefik dynamic config
(story 04-001), no deploy/validate playbooks or just recipes (story 05-001),
no vault edits, no host mutation — code and static validation only.

## Gates

- [ ] G1: role skeleton files exist (defaults, tasks/main, tasks/deploy-windows, handlers, meta, README) and every YAML file in the role parses
  CHECK: devbox run -- python3 -c "import yaml, pathlib; r = pathlib.Path('shared/active/02-config/ansible/roles/proxy-proxyfarm'); need = ['defaults/main.yml', 'tasks/main.yml', 'tasks/deploy-windows.yml', 'handlers/main.yml', 'meta/main.yml', 'README.md']; missing = [f for f in need if not (r / f).is_file()]; assert not missing, 'missing: ' + ','.join(missing); [list(yaml.safe_load_all(open(str(f)))) for f in r.rglob('*.yml')]; print('G1-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G1-OK

- [ ] G2: role passes ansible-playbook --syntax-check when wired into a minimal play (behavioral wiring validation)
  CHECK: sh -c 'printf -- "---\n- name: syntax-check harness for proxy-proxyfarm\n  hosts: windows_docker_hosts\n  gather_facts: false\n  roles:\n    - role: proxy-proxyfarm\n" > /tmp/g2-proxyfarm-syntax.yml; cd shared/active/02-config/ansible && devbox run -- ansible-playbook --syntax-check -i localhost, /tmp/g2-proxyfarm-syntax.yml > /tmp/g2-out.txt 2>&1; rc=$?; cat /tmp/g2-out.txt; test $rc -eq 0 && echo G2-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G2-OK

- [ ] G3: no host ports are published by any container task (no -p/--publish/--expose flag in deploy tasks), with positive control proving the scan detects a real published port
  CHECK: sh -c 'control=$(grep -cE "(^|[[:space:]])-p[[:space:]]" shared/active/02-config/ansible/roles/ai-acrm/tasks/deploy-windows.yml); test "$control" -gt 0 || { echo "positive control failed: scan cannot detect published ports in ai-acrm"; exit 1; }; bad=$(grep -nE "(^|[[:space:]])-p[[:space:]]|--publish|--expose" shared/active/02-config/ansible/roles/proxy-proxyfarm/tasks/deploy-windows.yml || true); test -z "$bad" || { echo "published ports found:"; echo "$bad"; exit 1; }; echo G3-OK control=$control'
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G3-OK

- [ ] G4: container topology matches the PRD — three docker run deploys with correct modes (console/api/scheduler), all on proxyfarm-network, all mounting the shared volume at /app/data, and exactly the console and API (not the scheduler) join traefik-windows-network
  CHECK: devbox run -- python3 -c "import yaml; tasks = [t for t in yaml.safe_load(open('shared/active/02-config/ansible/roles/proxy-proxyfarm/tasks/deploy-windows.yml')) if t]; runs = [t for t in tasks if 'ansible.builtin.shell' in t and 'docker run -d' in str(t.get('ansible.builtin.shell', '')) and str(t.get('name', '')).startswith('Deploy proxyfarm')]; assert len(runs) == 3, 'expected 3 docker run deploys, got ' + str(len(runs)); modes = {m: t['ansible.builtin.shell'] for t in runs for m in ('console', 'api', 'scheduler') if m in str(t['name'])}; assert sorted(modes) == ['api', 'console', 'scheduler'], 'missing modes: ' + ','.join(sorted(modes)); ok = all(cmd.rstrip().split()[-1] == m and '--network {{ proxy_proxyfarm_network_name }}' in cmd and '/app/data' in cmd and '{{ proxy_proxyfarm_data_volume }}' in cmd for m, cmd in modes.items()); assert ok, 'mode/network/volume mismatch'; connects = [t for t in tasks if 'network connect' in str(t.get('ansible.builtin.shell', ''))]; assert len(connects) == 2, 'expected exactly 2 traefik network connect tasks, got ' + str(len(connects)); joined = ' '.join(str(t['ansible.builtin.shell']) for t in connects); assert 'proxy_proxyfarm_traefik_network_name' in joined, 'connects must target the traefik network variable'; assert 'scheduler' not in joined, 'scheduler must NOT join traefik-windows-network'; assert 'console' in joined and 'api' in joined, 'console and api must join traefik-windows-network'; print('G4-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G4-OK

- [ ] G5: secret hygiene — api key comes from vault_proxyfarm_api_key, the api deploy task is no_log, the key is forwarded as a bare -e PROXYFARM_API_KEY environment reference (not interpolated into the shell command string), and the assertion of a non-empty key exists; negative control proves the interpolation detector fires
  CHECK: devbox run -- python3 -c "import yaml; control = '-e PROXYFARM_API_KEY={{ x }}'; assert 'PROXYFARM_API_KEY={{' in control, 'negative control broken'; defaults = open('shared/active/02-config/ansible/roles/proxy-proxyfarm/defaults/main.yml').read(); assert 'vault_proxyfarm_api_key' in defaults, 'defaults must source key from vault_proxyfarm_api_key'; main = open('shared/active/02-config/ansible/roles/proxy-proxyfarm/tasks/main.yml').read(); assert 'proxy_proxyfarm_api_key' in main and 'length > 0' in main, 'tasks/main.yml must assert a non-empty key'; tasks = [t for t in yaml.safe_load(open('shared/active/02-config/ansible/roles/proxy-proxyfarm/tasks/deploy-windows.yml')) if t]; api = [t for t in tasks if 'api' in str(t.get('name', '')) and 'docker run -d' in str(t.get('ansible.builtin.shell', ''))]; assert len(api) == 1, 'expected one api docker run task'; t = api[0]; assert t.get('no_log') is True, 'api deploy task must be no_log'; cmd = t['ansible.builtin.shell']; assert 'PROXYFARM_API_KEY={{' not in cmd, 'key must not be interpolated into the shell command'; assert '-e PROXYFARM_API_KEY' in cmd.replace(chr(34), ''), 'key must be forwarded as a bare -e reference'; env = t.get('environment') or {}; assert 'PROXYFARM_API_KEY' in env, 'task environment must supply the key for bare -e forwarding'; print('G5-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G5-OK

- [ ] G6: hardening and operability — every docker run deploy sets restart unless-stopped, no-new-privileges, memory limit, pids limit, json-file log limits, and a mode-appropriate healthcheck (console HTTP probe, api probe without key material, scheduler process liveness)
  CHECK: devbox run -- python3 -c "import yaml; tasks = [t for t in yaml.safe_load(open('shared/active/02-config/ansible/roles/proxy-proxyfarm/tasks/deploy-windows.yml')) if t]; runs = [t for t in tasks if 'docker run -d' in str(t.get('ansible.builtin.shell', '')) and str(t.get('name', '')).startswith('Deploy proxyfarm')]; assert len(runs) == 3; need = ('--restart unless-stopped', '--security-opt no-new-privileges:true', '--memory', '--pids-limit', '--log-opt max-size', '--log-opt max-file', '--health-cmd'); missing = [(t['name'], f) for t in runs for f in need if f not in t['ansible.builtin.shell']]; assert not missing, str(missing); hcs = {m: t['ansible.builtin.shell'].split('--health-cmd', 1)[1] for t in runs for m in ('console', 'api', 'scheduler') if m in str(t['name'])}; assert 'urlopen' in hcs['console'] or 'urllib' in hcs['console'], 'console healthcheck must be an HTTP probe'; assert 'PROXYFARM_API_KEY' not in hcs['api'] and 'vault_' not in hcs['api'], 'api healthcheck must not contain key material'; assert '/proc' in hcs['scheduler'], 'scheduler healthcheck must be process-liveness based'; print('G6-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G6-OK

- [ ] G7: no hardcoded deployment values in role tasks/defaults — no literal tailnet IPs and no literal ports 4540/4541/8901/8899, with positive control proving detection
  CHECK: sh -c 'echo 8901 > /tmp/g7-control.txt; grep -q 8901 /tmp/g7-control.txt || { echo "positive control failed: grep cannot detect a planted port literal"; exit 1; }; bad=$(grep -rhE "100\.[0-9]+\.[0-9]+\.[0-9]+|4540|4541|8901|8899" shared/active/02-config/ansible/roles/proxy-proxyfarm/tasks/ shared/active/02-config/ansible/roles/proxy-proxyfarm/defaults/ shared/active/02-config/ansible/roles/proxy-proxyfarm/handlers/ 2>/dev/null | sed "s/#.*//" | grep -E "100\.[0-9]+\.[0-9]+\.[0-9]+|4540|4541|8901|8899" || true); test -z "$bad" || { echo "hardcoded values found:"; echo "$bad"; exit 1; }; echo G7-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G7-OK

- [ ] G8: volume ownership fix runs before container deploys using the proxyfarm image itself (no hardcoded UID), is idempotent, and the role never deletes the data volume
  CHECK: devbox run -- python3 -c "import yaml; tasks = [t for t in yaml.safe_load(open('shared/active/02-config/ansible/roles/proxy-proxyfarm/tasks/deploy-windows.yml')) if t]; names = [str(t.get('name', '')) for t in tasks]; own = [i for i, t in enumerate(tasks) if 'ownership' in str(t.get('name', '')).lower()]; assert len(own) == 1, 'expected exactly one volume ownership task'; i = own[0]; t = tasks[i]; cmd = str(t.get('ansible.builtin.shell', '')) + str(t.get('ansible.builtin.command', '')); assert 'chown' in cmd and 'proxyfarm:proxyfarm' in cmd, 'ownership task must chown to the in-image proxyfarm user'; assert '1000' not in cmd, 'ownership must not hardcode a UID'; assert '--user root' in cmd and '--entrypoint' in cmd, 'ownership task must run the image as root with entrypoint override'; deploys = [j for j, n in enumerate(names) if n.startswith('Deploy proxyfarm')]; assert deploys and i < min(deploys), 'ownership fix must run before container deploys'; assert t.get('changed_when') is False, 'ownership task must be idempotent'; assert 'volume rm' not in open('shared/active/02-config/ansible/roles/proxy-proxyfarm/tasks/deploy-windows.yml').read(), 'role must never delete the data volume'; print('G8-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G8-OK

- [ ] G9: handlers restart all three containers via docker CLI over the ssh tunnel (never community.docker on the Windows target), and meta declares role_name proxy_proxyfarm with Windows platform all
  CHECK: devbox run -- python3 -c "import yaml; handlers = [t for t in yaml.safe_load(open('shared/active/02-config/ansible/roles/proxy-proxyfarm/handlers/main.yml')) if t]; assert len(handlers) == 3, 'expected 3 restart handlers, got ' + str(len(handlers)); names = ' '.join(str(h.get('name', '')) for h in handlers); assert all(c in names for c in ('console', 'api', 'scheduler')), 'missing a restart handler'; assert all('ansible.builtin.command' in h and 'docker restart' in str(h['ansible.builtin.command']) and h.get('delegate_to') == 'localhost' for h in handlers), 'handlers must use docker CLI restart delegated to localhost'; assert not [k for h in handlers for k in h if str(k).startswith('community.docker')], 'handlers must not use community.docker on the Windows target'; meta = yaml.safe_load(open('shared/active/02-config/ansible/roles/proxy-proxyfarm/meta/main.yml')); gi = meta['galaxy_info']; assert gi['role_name'] == 'proxy_proxyfarm', 'meta role_name must be proxy_proxyfarm'; assert 'Windows' in [p['name'] for p in gi['platforms']], 'meta must declare Windows platform'; print('G9-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G9-OK

- [ ] G10: ansible-lint scoped to the proxy-proxyfarm role reports zero failures
  CHECK: sh -c 'cd shared/active/02-config/ansible && devbox run -- ansible-lint roles/proxy-proxyfarm/ > /tmp/g10-out.txt 2>&1; rc=$?; tail -30 /tmp/g10-out.txt; test $rc -eq 0 && echo G10-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G10-OK

- [ ] G11: all three containers use the shared registry-pulled localnet-proxy-proxyfarm image, pulled (never built) via the LAN registry variable with the credsStore-free DOCKER_CONFIG pattern; negative control proves the build detector fires
  CHECK: devbox run -- python3 -c "import yaml; assert 'docker build' in 'x docker build y', 'negative control broken'; raw = open('shared/active/02-config/ansible/roles/proxy-proxyfarm/tasks/deploy-windows.yml').read(); assert 'docker build' not in raw, 'role must never build on target'; tasks = [t for t in yaml.safe_load(open('shared/active/02-config/ansible/roles/proxy-proxyfarm/tasks/deploy-windows.yml')) if t]; pulls = [t for t in tasks if 'docker pull' in str(t.get('ansible.builtin.command', '')) + str(t.get('ansible.builtin.shell', ''))]; assert len(pulls) >= 1, 'expected at least one pull task'; p = pulls[0]; cmd = str(p.get('ansible.builtin.command', '')) + str(p.get('ansible.builtin.shell', '')); assert 'proxy_proxyfarm_image' in cmd, 'pull must use the role image variable'; env = p.get('environment') or {}; assert 'DOCKER_CONFIG' in env, 'pull must use credsStore-free DOCKER_CONFIG'; defaults = open('shared/active/02-config/ansible/roles/proxy-proxyfarm/defaults/main.yml').read(); assert 'localnet-proxy-proxyfarm' in defaults, 'image name must be localnet-proxy-proxyfarm'; assert 'infra_registry' in defaults or 'local_registry' in defaults, 'image must be pulled via registry variables'; print('G11-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/6/infrahub
  EXPECT: G11-OK
