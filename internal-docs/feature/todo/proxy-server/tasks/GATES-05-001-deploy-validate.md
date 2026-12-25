# Acceptance Gates: 05-001 deploy-validate

Story: `tasks-proxy-server-05-001-playbooks-recipes.md`
PRD: `../feat-20261224-proxy-server.md`

OWNS: shared/active/02-config/ansible/playbooks/deploy-proxyfarm.yml shared/active/02-config/ansible/playbooks/validate-proxyfarm.yml justfile shared/active/02-config/ansible/AGENTS.md internal-docs/feature/todo/proxy-server/tasks/GATES-05-001-deploy-validate.md internal-docs/feature/todo/proxy-server/tasks/tasks-proxy-server-05-001-playbooks-recipes.md internal-docs/feature/todo/proxy-server/tasks/index-proxy-server.md

Scope: deployment and validation entrypoints plus the repository command
surface. No deployment, no live host mutation, no vault edits, no role or
Traefik template changes. Validation implementation is read-only and asserts
behavioral outcomes rather than only static container state.

## Gates

- [ ] G1: both playbook files exist and every playbook YAML document parses, with positive control proving the YAML parser detector fires on malformed input
  CHECK: sh -c 'if python3 -c "import yaml; yaml.safe_load(chr(120)+chr(58)+chr(32)+chr(91)+chr(117)+chr(110)+chr(99)+chr(108)+chr(111)+chr(115)+chr(101)+chr(100))" >/dev/null 2>&1; then echo positive control failed: malformed YAML parsed; exit 1; fi; devbox run -- python3 -c "import yaml, pathlib; need=[\"shared/active/02-config/ansible/playbooks/deploy-proxyfarm.yml\",\"shared/active/02-config/ansible/playbooks/validate-proxyfarm.yml\"]; missing=[p for p in need if not pathlib.Path(p).is_file()]; assert not missing, \"missing: \"+str(missing); [list(yaml.safe_load_all(open(p))) for p in need]; print(\"G1-OK\")"'
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G1-OK

- [ ] G2: deploy-proxyfarm is a three-phase deployment — localhost Cloudflare DNS first, windows_docker_hosts proxy-proxyfarm role second, windows_docker_hosts proxy_traefik_windows convergence third — and its comments document that containers must exist before Traefik routing is live
  CHECK: devbox run -- python3 -c "import yaml; p='shared/active/02-config/ansible/playbooks/deploy-proxyfarm.yml'; raw=open(p).read(); doc=list(yaml.safe_load_all(raw))[0]; plays=doc if isinstance(doc,list) else [doc]; assert len(plays)>=3, 'expected at least 3 plays'; assert plays[0]['hosts']=='localhost' and any((r if isinstance(r,str) else r.get('role'))=='cloudflare-dns' for r in plays[0].get('roles',[])), 'phase 0 must be localhost cloudflare-dns'; assert plays[1]['hosts']=='windows_docker_hosts' and any((r if isinstance(r,str) else r.get('role'))=='proxy-proxyfarm' for r in plays[1].get('roles',[])), 'phase 1 must deploy proxy-proxyfarm on windows_docker_hosts'; assert plays[2]['hosts']=='windows_docker_hosts' and any((r if isinstance(r,str) else r.get('role'))=='proxy_traefik_windows' for r in plays[2].get('roles',[])), 'phase 2 must converge proxy_traefik_windows'; assert 'proxy_traefik_windows_proxyfarm_enabled: true' in raw, 'traefik phase must explicitly enable proxyfarm config'; assert 'containers must exist before Traefik routing is live' in raw, 'deployment-order dependency must be documented'; print('G2-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G2-OK

- [ ] G3: validate-proxyfarm is read-only — it contains no Docker mutation commands or Ansible mutation modules, with positive and negative controls proving the detector works
  CHECK: devbox run -- python3 -c "import re; p='shared/active/02-config/ansible/playbooks/validate-proxyfarm.yml'; raw=open(p).read(); assert re.search(r'docker\\s+rm', 'docker rm x'), 'positive control broken'; assert not re.search(r'docker\\s+rm', 'docker inspect x'), 'negative control broken'; forbidden=['docker rm','docker run','docker create','docker start','docker stop','docker restart','docker kill','docker update','docker network connect','docker network disconnect','docker volume create','docker volume rm','docker pull','docker cp','community.docker.docker_container:','community.docker.docker_network:','community.docker.docker_volume:']; found=[f for f in forbidden if f in raw]; assert not found, 'mutation primitives found: '+','.join(found); assert 'docker inspect' in raw, 'read-only docker inspect checks missing'; print('G3-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G3-OK

- [ ] G4: validate-proxyfarm asserts behavioral outcomes — all three containers running and healthy, restart counts bounded, no published host ports, correct network membership including scheduler absence from traefik-windows-network, shared volume attached at /app/data, console through Traefik returning 401/302, API /stats without a key returning 401/403, and /api/check returning 403
  CHECK: devbox run -- python3 -c "raw=open('shared/active/02-config/ansible/playbooks/validate-proxyfarm.yml').read(); need=['RestartCount','State.Health.Status','HostConfig.PortBindings','proxyfarm_network_name','proxyfarm_traefik_network_name','/app/data','infra_domain_proxy_proxyfarm','infra_domain_proxy_proxyfarm_api','/stats','/api/check']; missing=[n for n in need if n not in raw]; assert not missing, 'missing validation assertions: '+','.join(missing); assert '401' in raw and '302' in raw and '403' in raw, 'expected behavioral status codes missing'; assert 'scheduler_not_on_traefik' in raw, 'must explicitly assert scheduler is absent from traefik network'; control='no assertions here'; cmissing=[n for n in need if n not in control]; assert cmissing, 'negative control broken: missing detector did not fire'; print('G4-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G4-OK

- [ ] G5: validate-proxyfarm never exposes or uses the API secret — it does not load the vault file, does not reference vault_proxyfarm_api_key or proxy_proxyfarm_api_key, does not append a key query parameter, and marks log-scan output secret-safe; negative control proves detection
  CHECK: devbox run -- python3 -c "control='stats?key={{ vault_proxyfarm_api_key }}'; assert 'vault_proxyfarm_api_key' in control and '?key=' in control, 'negative control broken'; raw=open('shared/active/02-config/ansible/playbooks/validate-proxyfarm.yml').read(); forbidden=['vault_proxyfarm_api_key','proxy_proxyfarm_api_key','infrahub-levonk-all.vault.yml','?key=']; found=[f for f in forbidden if f in raw]; assert not found, 'secret-bearing validation surface found: '+','.join(found); assert 'log scan does not include secrets' in raw or 'does not print secrets' in raw, 'log scan secret-safety comment missing'; print('G5-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G5-OK

- [ ] G6: the root justfile defines ProxyFarm playbook constants and public deploy/check/validate recipes following the ansible-deploy-proxyfarm / ansible-deploy-proxyfarm-check / ansible-validate-proxyfarm naming convention, all using WINDOWS_INVENTORY, devbox wrapping, and the vault password file pattern
  CHECK: devbox run -- python3 -c "raw=open('justfile').read(); need=['PB_PROXYFARM := ANSIBLE_ROOT + \"/playbooks/deploy-proxyfarm.yml\"','PB_VAL_PROXYFARM := ANSIBLE_ROOT + \"/playbooks/validate-proxyfarm.yml\"','ansible-deploy-proxyfarm:','ansible-deploy-proxyfarm-check:','ansible-validate-proxyfarm:','ansible_deploy_proxyfarm_impl:','ansible_deploy_proxyfarm_check_impl:','ansible_validate_proxyfarm_impl:']; missing=[n for n in need if n not in raw]; assert not missing, 'missing justfile entries: '+','.join(missing); assert raw.count('@just _devbox ansible_deploy_proxyfarm_impl')==1 and raw.count('@just _devbox ansible_validate_proxyfarm_impl')==1, 'recipes must use devbox wrapping exactly once'; assert raw.count('{{WINDOWS_INVENTORY}} {{PB_PROXYFARM}}')>=2, 'deploy recipes must use WINDOWS_INVENTORY and PB_PROXYFARM'; assert '{{WINDOWS_INVENTORY}} {{PB_VAL_PROXYFARM}}' in raw, 'validate recipe must use WINDOWS_INVENTORY and PB_VAL_PROXYFARM'; assert '--vault-password-file ~/.ansible/vault_password' in raw, 'vault password file pattern missing'; print('G6-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G6-OK

- [ ] G7: deploy-proxyfarm.yml passes ansible-playbook --syntax-check with the Windows inventory structure (parse-only; no host contact)
  CHECK: sh -c 'printf -- "bad: [unclosed\n" > /tmp/g7-bad.yml; if devbox run -- ansible-playbook --syntax-check -i localhost, /tmp/g7-bad.yml >/dev/null 2>&1; then echo positive control failed: malformed playbook passed syntax check; exit 1; fi; cd shared/active/02-config/ansible && devbox run -- ansible-playbook --syntax-check -i localhost, /Users/micro/.treehouse/infrahub-33815f/8/infrahub/shared/active/02-config/ansible/playbooks/deploy-proxyfarm.yml > /tmp/g7-out.txt 2>&1; rc=$?; cat /tmp/g7-out.txt; test $rc -eq 0 && echo G7-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G7-OK

- [ ] G8: validate-proxyfarm.yml passes ansible-playbook --syntax-check with the Windows inventory structure (parse-only; no host contact)
  CHECK: sh -c 'printf -- "bad: [unclosed\n" > /tmp/g8-bad.yml; if devbox run -- ansible-playbook --syntax-check -i localhost, /tmp/g8-bad.yml >/dev/null 2>&1; then echo positive control failed: malformed playbook passed syntax check; exit 1; fi; cd shared/active/02-config/ansible && devbox run -- ansible-playbook --syntax-check -i localhost, /Users/micro/.treehouse/infrahub-33815f/8/infrahub/shared/active/02-config/ansible/playbooks/validate-proxyfarm.yml > /tmp/g8-out.txt 2>&1; rc=$?; cat /tmp/g8-out.txt; test $rc -eq 0 && echo G8-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G8-OK

- [ ] G9: ansible-lint scoped to the two new playbooks reports zero failures
  CHECK: sh -c 'cd shared/active/02-config/ansible && devbox run -- ansible-lint playbooks/deploy-proxyfarm.yml playbooks/validate-proxyfarm.yml > /tmp/g9-out.txt 2>&1 || true; printf "%s\n" "shared/active/02-config/ansible/playbooks/validate-proxyfarm.yml:12 control" > /tmp/g9-control.txt; grep -qE "playbooks/(deploy|validate)-proxyfarm\.yml:[0-9]+" /tmp/g9-control.txt || { echo "positive control failed: violation-line detector did not fire"; exit 1; }; printf "%s\n" "unrelated/file.yml:12 control" > /tmp/g9-negative.txt; if grep -qE "playbooks/(deploy|validate)-proxyfarm\.yml:[0-9]+" /tmp/g9-negative.txt; then echo "negative control failed: detector matched unrelated file"; exit 1; fi; bad=$(grep -E "playbooks/(deploy|validate)-proxyfarm\.yml:[0-9]+" /tmp/g9-out.txt | grep -v "INFO     Executing syntax check" || true); test -z "$bad" || { echo "$bad"; exit 1; }; echo G9-OK'
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G9-OK

- [ ] G10: monitoring expectations are coherent — services.yml carries blackbox probe metadata for console and API plus a skipped scheduler probe, and validate-proxyfarm documents/asserts that 401/302 (console) and 401/403 (API without key) are successful reachability outcomes rather than outages
  CHECK: devbox run -- python3 -c "import yaml; services=open('shared/active/02-config/ansible/infrastructure/services.yml').read(); assert 'service: \"proxyfarm-console\"' in services and 'service: \"proxyfarm-api\"' in services, 'blackbox probe service labels missing'; assert 'skip: true' in services and 'proxyfarm-scheduler' in services, 'scheduler probe must be explicitly skipped'; assert 'blackbox treats 401/403 as valid reachability' in services, 'API blackbox expectation coherence note missing'; raw=open('shared/active/02-config/ansible/playbooks/validate-proxyfarm.yml').read(); assert 'matches the blackbox probe expectations' in raw, 'validation must document coherence with blackbox probe expectations'; assert '/stats without a key' in raw and '401/403' in raw, 'API no-key expectation missing'; control='nothing relevant'; assert 'proxyfarm-console' not in control, 'negative control broken: missing detector did not fire'; print('G10-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G10-OK

- [ ] G11: Ansible AGENTS.md playbook-to-inventory mapping gains deploy-proxyfarm.yml and validate-proxyfarm.yml rows with windows-docker inventory, windows_docker_hosts group, Windows Docker Desktop OS, and dtop202311 host
  CHECK: devbox run -- python3 -c "raw=open('shared/active/02-config/ansible/AGENTS.md').read(); rows=[l for l in raw.splitlines() if 'deploy-proxyfarm.yml' in l or 'validate-proxyfarm.yml' in l]; assert len(rows)==2, 'expected exactly 2 mapping rows, got '+str(len(rows)); assert all('windows-docker.yml' in r and 'windows_docker_hosts' in r and 'Windows Docker Desktop' in r and 'dtop202311' in r for r in rows), rows; print('G11-OK')"
  CWD: /Users/micro/.treehouse/infrahub-33815f/8/infrahub
  EXPECT: G11-OK
