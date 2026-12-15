# SBOM scanning as a vulnix replacement (2026-12-15)

## Recommendation

**Reject** sbomnix plus grype or osv-scanner as a replacement for vulnix, and do not add it as a scheduled complement.

The fleet scanner looks at installed store paths and profiles. On that input, sbomnix 1.8.0 emits only `pkg:nix` PURLs and mostly synthetic CPEs. osv-scanner then drops those packages as unscannable. grype matches the synthetic CPEs against NVD, which is the same name-collision method vulnix already uses. It reproduces the Ada false positive, adds new ones, and misses a confirmed Brotli hit. Ecosystem-aware purl matching, the reason to switch, did not occur.

No scanner flag, alternate script, or package install is added. The default remains vulnix.

## What was measured

Control machine `lzkmm2026` (aarch64-darwin), local Nix store only. No fleet host was changed.

Primary target, both days: `/run/current-system`, resolved to

`/nix/store/kv04lygs0mlj67dqgnlqsalgk983mqkg-darwin-system-26.11.4cff07d`

That is the live nix-darwin 26.11 system closure. sbomnix, grype, and osv-scanner were run against it on 2026-12-14. vulnix 1.12.5 was run against the same path on 2026-12-15 with a warm NVD cache. The store path had not changed.

Secondary target: the active user profile `/nix/store/gr28l548l4j1w6g1d1v90ml9k1d83si7-profile`. sbomnix aborted. vulnix completed. There is no SBOM overlap for that profile.

Collected fleet reports under `.cache/nix-vulnix-reports/` were not present in this worktree.

| Tool | Version | What it produced | Time |
| --- | --- | --- | --- |
| sbomnix | 1.8.0 | CycloneDX 1.4, 486 components, runtime closure | 3s, exit 0 |
| grype | 0.115.0, DB schema v6.1.10 built 2026-12-14T06:33:18Z | 331 matches on that SBOM | 91s database update, then 3s, exit 0 |
| osv-scanner | version string not retained; `--sbom` already deprecated in favor of `-L` | 0 vulnerabilities | under 1s, exit 0 |
| vulnix | 1.12.5 | 30 affected derivations | 4s warm cache, exit 2 (findings) |

sbomnix's own metadata on the SBOM says nixpkgs enrichment was skipped because the target was a store path. All 486 PURLs are `pkg:nix`. 62 components have an empty version. All 486 have a CPE: 419 are synthetic (`vendor` and `product` equal the Nix name) and 67 were rewritten by sbomnix's CPE dictionary (for example `openssh` became `openbsd:openssh`). No component has a license. A probe of nixpkgs-unstable on 2026-12-15 found `meta.knownVulnerabilities` unset for `ada`, `brotli`, `curl`, `git`, and `openssh`, so a flakeref scan would not have filled in a Nix-maintained vulnerability list for those packages either.

## Same-closure comparison

vulnix reported 29 package names and 308 unique CVEs. grype reported 30 package names and 331 unique CVEs. Every grype match was `nvd:cpe` via `cpe-match`. None was a purl match. Severity on the grype run: 11 critical, 109 high, 184 medium, 27 low.

Of the package names with at least one finding, 16 were reported by both, 13 only by vulnix, and 14 only by grype. On the 16 shared names, 251 CVE rows matched exactly, 12 were vulnix-only, and 36 were grype-only. 173 of the 251 shared rows are `ffmpeg` 9.0.1. Agreement is mostly both tools accepting the same large ffmpeg CPE history, which this spike did not adjudicate one by one.

vulnix-only names: `brotli`, `cargo`, `cjson`, `container`, `coreutils`, `curl`, `gzip`, `jq`, `orc`, `patch`, `rsync`, `snappy`, `unbound`.

grype-only names: `docker`, `flock`, `gnutls`, `harfbuzz`, `libass`, `libpcap`, `libssh`, `p11-kit`, `pixman`, `podman`, `qemu`, `speex`, `spice`, `zoom`.

osv-scanner read 486 packages, filtered 464 as local or unscannable, and returned no results. A second run that kept filtered packages still showed an empty ecosystem on every remaining package and zero vulnerabilities. That matches upstream vulnxscan's statement that OSV has no Nix ecosystem, so the official scanner cannot match `pkg:nix`. vulnxscan's own OSV client queries by name and version with no ecosystem, and its authors warn that this returns cross-ecosystem false positives. This spike used the official scanner, not that client.

## Findings checked by hand

These are the rows where the CVE text identifies a different product, or where the affected range was checked against the installed version. Everything else in the 300-CVE piles is unvalidated.

| Package | Version | CVE | vulnix | grype | Verdict |
| --- | --- | --- | --- | --- | --- |
| ada (Ada language library) | 4.0.0 | CVE-2024-9410 | yes | yes | False positive in both. The CVE is Ada.cx, a web product. sbomnix CPE was `cpe:2.3:a:ada:ada:4.0.0`. Same failure as the older `ada` 3.4.4 example, on the version installed now. |
| ShellCheck | 0.11.0 | CVE-2021-28794 | yes | yes | False positive in both. The CVE is the unofficial VS Code extension before 0.13.4, not koalaman ShellCheck. |
| openmp (LLVM) | 21.1.8 | CVE-2022-26345 | yes | yes | False positive in both. The CVE is Intel oneAPI Toolkit OpenMP before 2022.1. |
| flock (utility) | 0.4.0 | CVE-2010-1236, CVE-2010-3262 | no | yes | False positive in grype only. Both CVEs are the Flock browser. Synthetic CPE `flock:flock`. |
| brotli | 1.2.0 | CVE-2026-111497 | yes | no | True positive missed by grype. Google's CVE record affects 1.2.0 before 1.2.1 on all platforms. NVD's CPE vendor is `google`. sbomnix emitted `brotli:brotli`, so grype did not match. |
| git | 2.55.0 | CVE-2026-105437, CVE-2026-111760, CVE-2026-113408, CVE-2026-114466, CVE-2026-114467, CVE-2026-114469 | no | yes | Grype-only, and the product is Git. grype's fix list includes 2.55.1; the closure has 2.55.0. Descriptions are git-apply, git-merge, fast-import, and the xdiff heap overflow, not another product. |
| git | 2.55.0 | CVE-2021-21684, CVE-2022-30947, CVE-2022-36882, CVE-2022-36883, CVE-2022-36884, CVE-2022-38663 | yes | no | False positives in vulnix only. vulnxscan's own documentation uses this Jenkins git-plugin set as the example of vulnix's name heuristic. Zero overlap with the grype git CVEs. |
| brotli (user profile only) | 1.2.1 | CVE-2026-111497 | yes | not scanned | False positive in vulnix. 1.2.1 is the fixed release. The system closure does not contain this derivation; the profile scan does. |

Other vulnix-only descriptions that name the right upstream project, without a separate version-range audit: curl 8.21.0 (9 libcurl CVEs), cjson 1.7.19 (4), coreutils 9.11 (2), gzip 1.14 (2). grype missed curl entirely. Its CPE was `curl:curl`, not the historical `haxx:curl` vendor. jq 1.8.2 is a boundary case: the vulnix text says "1.8.2rc1 and earlier", so the final 1.8.2 may be a range error.

openssh 10.5p1 shows the same pattern at CVE level. The 10 shared CVEs are "before 10.6" / "before 10.6p2" issues. Several still do not apply to this macOS closure (musl without PAM, GSSAPI-only). grype's extra 10 include 2007–2014 RHEL, Fedora, and OPIE bugs, plus CVE-2023-51767 ("through 10.0") matched against 10.5p1. Extra grype rows here are not a coverage win.

openssl 3.6.3 was 24 for 24, the same CVE ids. That is agreement, not independent proof.

## Nix-store fit

The user-profile SBOM failed in 17 seconds: `No derivation metadata found` for the profile path, and sbomnix exited 1. vulnix on that same profile took 195 seconds, warned that `audacity` had no deriver, re-evaluated it from the nixpkgs tarball, and still wrote JSON (18 derivations, exit 2). The deriver problem did not go away. On a profile path, sbomnix failed closed and vulnix failed open.

Store-path mode is the mode the fleet can run. launchd and systemd units do not have a flake reference for the running closure. sbomnix documents that store paths skip nixpkgs metadata and that flakerefs are required for it. Even then, the unstable nixpkgs pin checked here does not publish `meta.knownVulnerabilities` for the sampled packages. Experimental `meta.identifiers.purl` support in current sbomnix does not help a closure whose derivations do not carry those identifiers. This SBOM had none.

nixpkgs-unstable on the same day already had brotli 1.2.1, git 2.56.1, openssh 10.6p2, and curl 8.23.0. The 26.11 closure is behind on those four. Moving the system pin forward removes the confirmed brotli hit and the grype git hits. A scanner swap does not.

## Operational fit

| Question | Result |
| --- | --- |
| Offline / cached | Store-path sbomnix did not fetch nixpkgs. vulnix used its local NVD cache. grype scanned a local DB after a 91s update; `GRYPE_DB_AUTO_UPDATE=false` is required for a later air-gapped run. osv-scanner never reached a useful query. |
| Cron | All four are single-shot CLIs. Cold grype needs a database download. Cold vulnix needs the NVD cache the role already keeps. |
| JSON | Yes. The shapes differ. The collector counts vulnix `affected_by` keys. grype is one JSON document of CPE matches and does not replace that file. |
| Exit code | Observed: vulnix 2 when findings exist, grype 0 with 331 findings, osv-scanner 0 with no findings, sbomnix 1 when the profile had no deriver. The existing wrapper already turns a successful vulnix JSON write into exit 0. A second scanner would need the same rule. Findings must not fail the timer. |
| Data freshness | grype DB built 2026-12-14. vulnix NVD cache was warm the next day. Neither is stale relative to the other on this spike. |
| Output quality | vulnix JSON is per derivation, with pname, version, drv path, CVE ids, CVSS, and description. grype is richer about match type and fix versions and has no Nix drv path of its own. osv-scanner's report was empty. |
| Sidecar / multi-arch | Not measured. grype's database and sbomnix's Python stack would both have to be added to the nix-sidecar image and to each host profile. That cost is not justified by these results. |

## Why there is no migration

Do not change `nix-vulnix-scan.sh`, the launchd/systemd units, or the nix-sidecar image. A thin flag that runs this pipeline would schedule a second CPE scan that still flags Ada, newly flags the Flock browser, misses Brotli, and cannot consume OSV.

Revisit only if a later SBOM of a real fleet closure contains non-`pkg:nix` PURLs that grype or OSV match without a CPE, and a repeat of the Ada and Brotli checks goes the right way. Until then, vulnix whitelist rules remain the way to retire confirmed name collisions. The git 2.55.0 gap is a vulnix false-negative class worth a whitelist review in the other direction: those six ids were absent from vulnix, not present and suppressed.

## Spike limits

- One machine and one system closure, plus a profile scan that produced no SBOM.
- sbomnix, grype, and osv-scanner were not rebuilt on 2026-12-15. Their binaries had left the Nix store. The 2026-12-14 reports were re-read, and they name the same store path `/run/current-system` still resolves to. vulnix was re-run.
- osv-scanner's version string was not saved in the log.
- sbomnix 2.x and `vulnxscan` were not run as a joined report. The component tools were. Upstream's own vulnxscan doc already says OSV-without-ecosystem is a false-positive source and that store-path input skips nixpkgs metadata.
- The 173 shared ffmpeg CVEs, and most of the openssl, libxml2, sqlite, and libssh2 overlaps, were not opened one by one.
- curl, cjson, coreutils, and gzip were checked by description text only.
- No Windows sidecar closure and no other fleet host was scanned.
- No deployment. Turning any of this on is a separate change.

## References

- [sbomnix](https://github.com/tiiuae/sbomnix) and its [vulnxscan documentation](https://github.com/tiiuae/sbomnix/blob/main/doc/vulnxscan.md)
- [vulnix](https://github.com/nix-community/vulnix)
- [grype](https://github.com/anchore/grype)
- [osv-scanner](https://google.github.io/osv-scanner/)
- CVE-2024-9410 (Ada.cx), CVE-2026-111497 (Google Brotli, fixed in 1.2.1), CVE-2021-28794 (VS Code ShellCheck extension), CVE-2010-1236 and CVE-2010-3262 (Flock browser), CVE-2022-26345 (Intel oneAPI OpenMP)
