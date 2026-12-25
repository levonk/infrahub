# Acceptance Gates: 01-001 image-packaging

OWNS: shared/active/03-container/services/proxy/proxyfarm/** scripts/build-and-push-images.sh internal-docs/feature/todo/proxy-server/tasks/GATES-01-001-image-packaging.md internal-docs/feature/todo/proxy-server/tasks/tasks-proxy-server-01-001-image-packaging.md internal-docs/feature/todo/proxy-server/tasks/index-proxy-server.md
Scope: ProxyFarm pinned image packaging only; no registry push, no deployment, no host mutation.

- [x] G1: Dockerfile and required support files exist with a multi-stage frontend/runtime structure
  CWD: ../../../../..
  CHECK: test -f shared/active/03-container/services/proxy/proxyfarm/docker/Dockerfile.proxyfarm && test -f shared/active/03-container/services/proxy/proxyfarm/docker/entrypoint.sh && test -f shared/active/03-container/services/proxy/proxyfarm/pnpm-lock.yaml && test -f shared/active/03-container/services/proxy/proxyfarm/pnpm-workspace.yaml && test -f shared/active/03-container/services/proxy/proxyfarm/patches/disable-api-check.patch && grep -q '^FROM .*node:2[2-9].*frontend' shared/active/03-container/services/proxy/proxyfarm/docker/Dockerfile.proxyfarm && grep -q '^FROM python:3\.12-slim' shared/active/03-container/services/proxy/proxyfarm/docker/Dockerfile.proxyfarm && printf 'G1_PASS'
  EXPECT: G1_PASS
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/3/infrahub shell=/bin/sh fp=sha256:184926e24932269e/7b

- [x] G2: upstream archive is pinned and SHA256 verification fails closed during build
  CWD: ../../../../..
  CHECK: df=shared/active/03-container/services/proxy/proxyfarm/docker/Dockerfile.proxyfarm; grep -q 'b268b7419313b83d1b26f473ab478b2e54b5b63d' "$df" && grep -q '9960d9a17a667353c8b8c10c520b41f6ca953c3ded29fb9e005b51b8b6e20653' "$df" && grep -Eq 'sha256sum.*(-c|proxy-server\.tar\.gz)' "$df" && grep -Eq 'exit 1|sha256sum.*&&' "$df" && printf 'G2_PASS'
  EXPECT: G2_PASS
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/3/infrahub shell=/bin/sh fp=sha256:c5f111e563d9ddd0/7b

- [x] G3: console dependency installation is deterministic and esbuild is the only approved dependency build
  CWD: ../../../../..
  CHECK: d=shared/active/03-container/services/proxy/proxyfarm; test -s "$d/pnpm-lock.yaml" && grep -q '^lockfileVersion:' "$d/pnpm-lock.yaml" && test "$(cat "$d/pnpm-workspace.yaml")" = "$(printf 'allowBuilds:\n  esbuild: true')" && grep -q 'pnpm install --frozen-lockfile' "$d/docker/Dockerfile.proxyfarm" && grep -q 'pnpm run build' "$d/docker/Dockerfile.proxyfarm" && printf 'G3_PASS'
  EXPECT: G3_PASS
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/3/infrahub shell=/bin/sh fp=sha256:56b38407ac56382e/7b

- [x] G4: /api/check hardening patch is present, scoped, and applied at build time
  CWD: ../../../../..
  CHECK: d=shared/active/03-container/services/proxy/proxyfarm; grep -q '/api/check' "$d/patches/disable-api-check.patch" && grep -Eq '403|disabled' "$d/patches/disable-api-check.patch" && grep -q 'patch.*disable-api-check\.patch' "$d/docker/Dockerfile.proxyfarm" && test "$(grep -c '^+++' "$d/patches/disable-api-check.patch")" -eq 1 && printf 'G4_PASS'
  EXPECT: G4_PASS
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/3/infrahub shell=/bin/sh fp=sha256:d9bf420ec619225d/7b

- [x] G5: runtime is non-root, uses /app/data, and supports api console scheduler modes with required ports and scheduler cadence
  CWD: ../../../../..
  CHECK: d=shared/active/03-container/services/proxy/proxyfarm; grep -q '^USER ' "$d/docker/Dockerfile.proxyfarm" && grep -q '/app/data' "$d/docker/Dockerfile.proxyfarm" && grep -q 'ENTRYPOINT' "$d/docker/Dockerfile.proxyfarm" && grep -q '^api)' "$d/docker/entrypoint.sh" && grep -q '^console)' "$d/docker/entrypoint.sh" && grep -q '^scheduler)' "$d/docker/entrypoint.sh" && grep -q 'python -I scheduler.py run' "$d/docker/entrypoint.sh" && grep -q 'sleep 900' "$d/docker/entrypoint.sh" && grep -q '8899' "$d/docker/entrypoint.sh" && grep -q '8901' "$d/docker/entrypoint.sh" && printf 'G5_PASS'
  EXPECT: G5_PASS
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/3/infrahub shell=/bin/sh fp=sha256:2f30e60a3fb7102f/7b

- [x] G6: image source contains no embedded deployment secrets or client-specific network/domain values, verified with a positive detector control
  CWD: ../../../../..
  CHECK: d=shared/active/03-container/services/proxy/proxyfarm; positive_control=$(mktemp); printf 'token=secret levonk.com 100.90.22.85\n' > "$positive_control"; grep -Eq 'levonk\.com|100\.90\.22\.85|vault_proxyfarm_api_key|BEGIN [A-Z ]*PRIVATE KEY' "$positive_control" >/dev/null || { rm -f "$positive_control"; exit 1; }; rm -f "$positive_control"; ! grep -R -n -E 'levonk\.com|100\.90\.22\.85|100\.81\.103\.34|vault_proxyfarm_api_key|BEGIN [A-Z ]*PRIVATE KEY' "$d" >/dev/null && printf 'G6_PASS'
  EXPECT: G6_PASS
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/3/infrahub shell=/bin/sh fp=sha256:3c7e30f47d628917/7b

- [x] G7: image is registered in the build pipeline with the required name and established format
  CWD: ../../../../..
  CHECK: grep -q '"localnet-proxy-proxyfarm|docker/Dockerfile.proxyfarm|proxy/proxyfarm|linux/amd64"' scripts/build-and-push-images.sh && printf 'G7_PASS'
  EXPECT: G7_PASS
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/3/infrahub shell=/bin/sh fp=sha256:59c8b3c757911fde/7b

- [x] G8: service image README documents build, runtime modes, pinned update process, and security posture
  CWD: ../../../../..
  CHECK: r=shared/active/03-container/services/proxy/proxyfarm/README.md; test -f "$r" && grep -qi 'build' "$r" && grep -q 'api' "$r" && grep -q 'console' "$r" && grep -q 'scheduler' "$r" && grep -qi 'update' "$r" && grep -qi 'security' "$r" && printf 'G8_PASS'
  EXPECT: G8_PASS
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/3/infrahub shell=/bin/sh fp=sha256:221c1ef6c5a31202/7b

- [x] G9: shell and Dockerfile static validation passes
  CWD: ../../../../..
  CHECK: d=shared/active/03-container/services/proxy/proxyfarm; sh -n "$d/docker/entrypoint.sh" && test "$(grep -c '^FROM ' "$d/docker/Dockerfile.proxyfarm")" -ge 2 && test "$(grep -c '^ENTRYPOINT' "$d/docker/Dockerfile.proxyfarm")" -eq 1 && test "$(grep -c '^CMD' "$d/docker/Dockerfile.proxyfarm")" -eq 1 && awk 'BEGIN{bad=0} /^[[:space:]]*COPY / && $0 !~ /--from=/ && $0 !~ /^COPY (pnpm-lock.yaml|pnpm-workspace.yaml|patches\/disable-api-check.patch|docker\/entrypoint.sh) / {bad=1} END{exit bad}' "$d/docker/Dockerfile.proxyfarm" && printf 'G9_PASS'
  EXPECT: G9_PASS
  EVIDENCE: met exit=0 cwd=/Users/micro/.treehouse/infrahub-33815f/3/infrahub shell=/bin/sh fp=sha256:abe1a7a1d282f2f0/7b

- [x] G10: console mode does not use python -I (isolated mode strips the script directory from sys.path, breaking console.py's sibling import web); api/scheduler may keep -I because they are stdlib-only
  CWD: ../../../../..
  CHECK: d=shared/active/03-container/services/proxy/proxyfarm; grep -q 'python -I scheduler.py' "$d/docker/entrypoint.sh" || { echo 'positive control failed: scheduler -I missing'; exit 1; }; awk '/^console\)/,/;;/' "$d/docker/entrypoint.sh" | grep -q -- '-I' && { echo 'console mode still uses python -I'; exit 1; }; grep -q 'python console.py' "$d/docker/entrypoint.sh" && printf 'G10_PASS'
  EXPECT: G10_PASS
