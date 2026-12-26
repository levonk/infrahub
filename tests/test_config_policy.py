"""Config-policy unit tests for Ansible playbooks and infrastructure vars.

Catches the class of bug that made search.levonk.com intermittently
NXDOMAIN ("server not found"): a tailnet-only DNS record pointing at a
*.ts.net CNAME, which MagicDNS fails when the tailnet name is reached by
chasing a CNAME across zones. Also guards missing record fields,
A records pointing at hostnames, and infra_* variable references that
are defined nowhere.

Run inside devbox:  python3 -m unittest discover -s tests -v
                  (or: just test-config)
Dependencies: stdlib + PyYAML only — both already in the devbox env.
"""

import re
import unittest
import warnings
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
ANSIBLE = ROOT / "shared" / "active" / "02-config" / "ansible"
CLIENT = ROOT / "levonk" / "active" / "02-config" / "ansible"
DNS_PLAYBOOK = ANSIBLE / "playbooks" / "configure-cloudflare-dns.yml"

# Directories whose *.yml files define top-level variables. Vault files
# are skipped (ciphertext; vault vars use the vault_ prefix anyway).
VAR_DIRS = [
    ANSIBLE / "infrastructure",
    ANSIBLE / "group_vars",
    ANSIBLE / "vars",
    CLIENT / "infrastructure",
    CLIENT / "inventories" / "group_vars",
    CLIENT / "host_vars",
]

IPV4 = re.compile(r"^\d{1,3}(\.\d{1,3}){3}$")
INFRA_VAR_REF = re.compile(r"\binfra_[a-z0-9_]+\b")
TSNET_TARGET = re.compile(r"ts_fqdn|tailscale_fqdn|\.ts\.net")
# YAML comments: '#' at line start or preceded by whitespace.
_COMMENT = re.compile(r"(?m)(^|\s)#.*$")

# Pre-existing undefined infra_* references (technical debt). These are
# referenced by playbooks but defined in no var file — mostly dead
# | default() fallbacks in deploy-omnigent/deploy-langfuse/test-* that
# would explode at render time if ever reached, plus a few legit
# `is defined` guards. New missing vars FAIL the test; shrinking this
# baseline is welcome — remove an entry when you fix its definition.
KNOWN_UNDEFINED_INFRA_VARS = {
    "infra_count_zero",
    "infra_network_ai_subnet",
    "infra_network_ai_subnet_alt_ip_30",
    "infra_network_ai_subnet_gateway",
    "infra_network_ai_subnet_ip_13",
    "infra_network_ai_subnet_ip_14",
    "infra_network_ai_subnet_ip_17",
    "infra_network_ai_subnet_ip_18",
    "infra_network_ai_subnet_ip_30",
    "infra_network_external_dns_test",
    "infra_network_ip_omniroute_1",
    "infra_network_ip_omniroute_2",
    "infra_network_lan_gateway_1",
    "infra_network_lan_gateway_2",
    "infra_network_lan_host_2",
    "infra_network_monitoring_subnet",
    "infra_network_monitoring_subnet_ip_10",
    "infra_network_monitoring_subnet_ip_11",
    "infra_network_monitoring_subnet_ip_20",
    "infra_network_monitoring_subnet_ip_30",
    "infra_network_monitoring_subnet_ip_40",
    "infra_network_monitoring_subnet_ip_50",
    "infra_network_private_class_b",
    "infra_network_proxy_alt_subnet",
    "infra_network_proxy_alt_subnet_ip_30",
    "infra_network_proxy_subnet",
    "infra_network_proxy_subnet_gateway",
    "infra_network_proxy_subnet_ip_10",
    "infra_network_proxy_subnet_ip_20",
    "infra_network_proxy_subnet_ip_30",
}


def _strip_comments(text):
    return _COMMENT.sub(r"\1", text)


def _load_yaml(path):
    try:
        return yaml.safe_load(path.read_text(encoding="utf-8"))
    except yaml.YAMLError:
        return None


def _defined_vars():
    """All top-level variable names defined in plaintext var files."""
    keys = set()
    for d in VAR_DIRS:
        if not d.is_dir():
            continue
        for f in d.rglob("*.yml"):
            if f.name.endswith(".vault.yml"):
                continue
            doc = _load_yaml(f)
            if isinstance(doc, dict):
                keys.update(doc.keys())
    return keys


def _dns_records():
    data = _load_yaml(DNS_PLAYBOOK)
    assert isinstance(data, list), f"{DNS_PLAYBOOK.name} did not parse to a play list"
    for play in data:
        if isinstance(play, dict) and "cloudflare_dns_records" in play.get("vars", {}):
            return play["vars"]["cloudflare_dns_records"]
    raise AssertionError("cloudflare_dns_records not found in vars")


class TestQnapTailscaleServePolicy(unittest.TestCase):
    """QNAP Tailscale Serve intent, backend isolation, and validation wiring."""

    @classmethod
    def setUpClass(cls):
        cls.qnap_vars = _load_yaml(CLIENT / "inventories" / "group_vars" / "qnap_hosts.yml")
        cls.domains = _load_yaml(CLIENT / "infrastructure" / "domains.yml")
        cls.validate_play = _load_yaml(ANSIBLE / "playbooks" / "validate-qnap.yml")
        cls.role_tasks = _load_yaml(ANSIBLE / "roles" / "storage-qnap" / "tasks" / "main.yml")

    def test_serve_intent_uses_tailnet_identity_and_loopback_backend(self):
        self.assertTrue(self.qnap_vars["storage_qnap_tailscale_serve_enabled"])
        self.assertEqual(
            self.qnap_vars["storage_qnap_tailscale_serve_fqdn"],
            "{{ infra_tailscale_fqdn_qnap }}",
        )
        self.assertEqual(self.qnap_vars["storage_qnap_tailscale_serve_backend_scheme"], "https+insecure")
        self.assertEqual(
            self.qnap_vars["storage_qnap_tailscale_serve_backend_host"],
            "{{ infra_network_bind_localhost }}",
        )
        self.assertIn(
            "storage_qnap_tailscale_serve_backend_port",
            self.qnap_vars["storage_qnap_tailscale_serve_target"],
        )

    def test_qnap_tailscale_identity_is_schema_defined(self):
        tailnet = self.domains["infra_tailscale_tailnet"]
        self.assertTrue(self.domains["infra_tailscale_fqdn_qnap"].endswith("." + tailnet))
        self.assertRegex(self.domains["infra_tailscale_ip_qnap"], IPV4)

    def test_validation_checks_config_and_trusted_controller_tls(self):
        tasks = self.validate_play[0]["tasks"]
        uri_task = next(
            task for task in tasks
            if task.get("name") == "Check trusted HTTPS through Tailscale Serve from the controller"
        )
        self.assertEqual(uri_task.get("delegate_to"), "localhost")
        self.assertTrue(uri_task["ansible.builtin.uri"]["validate_certs"])
        self.assertIn("storage_qnap_tailscale_serve_fqdn", uri_task["ansible.builtin.uri"]["url"])

    def test_role_checks_https_prerequisite_before_mutating_serve(self):
        task = next(
            item for item in self.role_tasks
            if item.get("name") == "Configure Tailscale Serve for trusted QTS HTTPS administration"
        )
        raw = task["ansible.builtin.raw"]
        self.assertIn('"CertDomains":', raw)
        self.assertIn('serve --bg --https=', raw)
        self.assertIn('TAILSCALE_SERVE_CONFIGURED', raw)

    def test_web_restriction_manages_plaintext_qthttpd_daemon(self):
        task = next(
            item for item in self.role_tasks
            if item.get("name") == "Restrict QTS web interface to HTTPS and disable optional web server"
        )
        self.assertIn("daemon_mgr Qthttpd stop", task["ansible.builtin.raw"])
        tasks = self.validate_play[0]["tasks"]
        check = next(task for task in tasks if task.get("name") == "Check QTS web exposure restriction")
        self.assertIn("plaintext_qthttpd_state", check["ansible.builtin.raw"])


class TestDnsRecordPolicy(unittest.TestCase):
    """Policy checks over configure-cloudflare-dns.yml's record list."""

    @classmethod
    def setUpClass(cls):
        cls.records = _dns_records()

    def test_records_have_required_fields(self):
        """Every record entry has non-empty name, type, and content."""
        valid_types = {"A", "AAAA", "CNAME", "MX", "TXT", "SRV", "NS"}
        for i, r in enumerate(self.records):
            with self.subTest(index=i, record=r.get("name", "<no name>")):
                self.assertIsInstance(r, dict, f"record #{i} is not a mapping")
                self.assertTrue(r.get("name"), f"record #{i} missing name")
                self.assertTrue(r.get("content"), f"{r.get('name')} missing content")
                self.assertIn(r.get("type"), valid_types, f"{r.get('name')} bad type {r.get('type')!r}")

    def test_a_records_have_ip_content(self):
        """A records must resolve to an IP — literal or an *_ip variable.

        An A record pointing at a hostname is a Cloudflare API error.
        """
        for r in self.records:
            if r.get("type") != "A":
                continue
            content = str(r.get("content", ""))
            tokens = re.findall(r"[a-z0-9_]+", content.lower())
            with self.subTest(record=r.get("name")):
                self.assertTrue(
                    IPV4.match(content) or any("ip" in t for t in tokens),
                    f"A record {r.get('name')} content {content!r} is neither "
                    "an IPv4 literal nor an *_ip variable reference",
                )

    def test_cname_records_have_hostname_content(self):
        """CNAME records must not point at a bare IPv4 literal."""
        for r in self.records:
            if r.get("type") != "CNAME":
                continue
            content = str(r.get("content", ""))
            with self.subTest(record=r.get("name")):
                self.assertFalse(
                    IPV4.match(content),
                    f"CNAME {r.get('name')} points at bare IP {content!r}",
                )

    def test_search_record_is_direct_tailscale_ip(self):
        """Regression: search.* must be an A record to a Tailscale IP.

        MagicDNS intermittently NXDOMAINs tailnet names reached by chasing
        a CNAME from a public zone — see git history / PR #28. The record
        must stay A → infra_tailscale_ip_* (same pattern as stirling-api.nl).
        """
        search = [r for r in self.records if "proxy_search" in str(r.get("name", ""))]
        self.assertEqual(len(search), 1, "expected exactly one proxy_search record")
        with self.subTest(record=search[0].get("name")):
            self.assertEqual(search[0].get("type"), "A")
            self.assertIn("tailscale_ip", str(search[0].get("content", "")))

    def test_infra_vars_referenced_are_defined(self):
        """Every NEW infra_* var referenced by playbooks resolves to a
        definition. Tokens ending in '_' are prose wildcards like
        `infra_foo_*` in doc strings, never real var names — filtered out.
        Pre-existing debt is baselined in KNOWN_UNDEFINED_INFRA_VARS; a
        reference missing from BOTH var files and the baseline fails.
        """
        defined = _defined_vars()
        playbook_dir = ANSIBLE / "playbooks"
        referenced = set()
        for f in playbook_dir.glob("*.yml"):
            referenced.update(INFRA_VAR_REF.findall(_strip_comments(f.read_text(encoding="utf-8"))))
        referenced = {v for v in referenced if not v.endswith("_")}
        missing = sorted(v for v in referenced if v not in defined)
        new_missing = [v for v in missing if v not in KNOWN_UNDEFINED_INFRA_VARS]
        self.assertEqual(
            new_missing, [],
            "infra_* vars referenced in playbooks but not defined in any "
            "infrastructure/group_vars/host_vars file:\n  " + "\n  ".join(new_missing),
        )

    def test_warn_on_tsnet_cname_surface(self):
        """Report the residual *.ts.net CNAME surface (warning, not failure).

        Each of these records shares the same intermittent-NXDOMAIN flake
        that hit search.levonk.com. Migrated to A records they are fixed;
        tracked here so new additions are visible.
        """
        def _label(r):
            m = re.search(r"infra_domain_\w+", str(r.get("name", "")))
            return m.group(0) if m else str(r.get("name"))

        flaky = [
            _label(r)
            for r in self.records
            if r.get("type") == "CNAME" and TSNET_TARGET.search(str(r.get("content", "")))
        ]
        warnings.warn(
            f"{len(flaky)} CNAME records resolve into *.ts.net and share the "
            f"MagicDNS CNAME-chase NXDOMAIN flake: {', '.join(flaky)}",
            stacklevel=1,
        )


def _ansible_command_strings(node):
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "ansible.builtin.command" and isinstance(value, str):
                yield value
            else:
                yield from _ansible_command_strings(value)
    elif isinstance(node, list):
        for item in node:
            yield from _ansible_command_strings(item)


class TestMacPowerPolicy(unittest.TestCase):
    """Power-management policy for the macOS fleet."""

    @classmethod
    def setUpClass(cls):
        playbook = ANSIBLE / "playbooks" / "configure-macos-host.yml"
        data = _load_yaml(playbook)
        assert isinstance(data, list), f"{playbook.name} did not parse to a play list"
        cls.pmset_commands = [
            command
            for command in _ansible_command_strings(data)
            if command.startswith("pmset ")
        ]

    def _args_for(self, flag, setting):
        matches = []
        for command in self.pmset_commands:
            parts = command.split()
            if len(parts) == 4 and parts[1] == flag and parts[2] == setting:
                matches.append(int(parts[3]))
        return matches

    def test_ac_power_never_system_sleeps(self):
        self.assertEqual(self._args_for("-c", "sleep"), [0])

    def test_ac_power_display_sleep_has_timeout(self):
        values = self._args_for("-c", "displaysleep")
        self.assertEqual(len(values), 1)
        self.assertGreater(values[0], 0)

    def test_battery_display_sleep_has_timeout(self):
        values = self._args_for("-b", "displaysleep")
        self.assertEqual(len(values), 1)
        self.assertGreater(values[0], 0)

    def test_desktop_display_sleep_has_timeout(self):
        values = self._args_for("-a", "displaysleep")
        self.assertEqual(len(values), 1)
        self.assertGreater(values[0], 0)


class TestMacosBrowserCaskPatchPolicy(unittest.TestCase):
    """Scoped browser security patch lane for macOS Homebrew casks."""

    @classmethod
    def setUpClass(cls):
        playbook_path = ANSIBLE / "playbooks" / "patch-macos-browser-casks.yml"
        playbook = _load_yaml(playbook_path)
        assert isinstance(playbook, list), f"{playbook_path.name} did not parse to a play list"
        cls.play = playbook[0]

    def test_scope_is_exactly_chrome_and_edge(self):
        casks = self.play["vars"]["macos_browser_security_casks"]
        self.assertEqual(set(casks), {"google-chrome", "microsoft-edge"})
        self.assertEqual(casks["google-chrome"]["minimum_version"], "159.0.8154.113")
        self.assertEqual(casks["microsoft-edge"]["minimum_version"], "159.0.4402.72")

    def test_remediation_is_per_cask_not_upgrade_all(self):
        upgrade_tasks = [
            task for task in self.play["tasks"]
            if "community.general.homebrew_cask" in task
        ]
        self.assertEqual(len(upgrade_tasks), 1)
        module_args = upgrade_tasks[0]["community.general.homebrew_cask"]
        self.assertEqual(module_args["state"], "upgraded")
        self.assertNotIn("upgrade_all", module_args)
        self.assertEqual(upgrade_tasks[0]["loop"], "{{ macos_browser_security_casks | dict2items }}")
        self.assertTrue(upgrade_tasks[0]["become"])
        self.assertEqual(upgrade_tasks[0]["become_user"], "{{ macos_browser_security_brew_user }}")


class TestOrcaInteractiveInstallPolicy(unittest.TestCase):
    """Coverage and pinning policy for Orca on interactive machines."""

    def test_linux_release_is_pinned_and_hash_verified(self):
        defaults = _load_yaml(ANSIBLE / "roles" / "desktop-orca" / "defaults" / "main.yml")
        self.assertIsInstance(defaults, dict)
        version = defaults["desktop_orca_version"]
        self.assertRegex(version, r"^\d+\.\d+\.\d+$")
        self.assertNotIn("latest", defaults["desktop_orca_release_base_url"])

        packages = defaults["desktop_orca_packages"]
        self.assertEqual(set(packages), {"Debian", "RedHat"})
        expected_arches = {"x86_64", "aarch64"}
        for family in ("Debian", "RedHat"):
            self.assertEqual(set(packages[family]), expected_arches)
            for arch, package in packages[family].items():
                with self.subTest(family=family, arch=arch):
                    self.assertRegex(package["sha256"], r"^[0-9a-f]{64}$")
                    filename = package["filename"].replace("{{ desktop_orca_version }}", version)
                    self.assertIn(version, filename)
                    self.assertTrue(filename.endswith(".deb") if family == "Debian" else filename.endswith(".rpm"))

    def test_linux_inventory_targets_supported_interactive_hosts(self):
        inventory = _load_yaml(CLIENT / "inventories" / "localnet.yml")
        group = inventory["all"]["children"].get("interactive_linux_hosts", {})
        hosts = set((group.get("hosts") or {}).keys())
        self.assertIn("kckinai", hosts)
        self.assertNotIn("minime01", hosts, "armv7 has no upstream Orca package")

    def test_linux_playbook_uses_interactive_group_and_desktop_role(self):
        playbook = _load_yaml(ANSIBLE / "playbooks" / "install-orca-linux-desktop.yml")
        self.assertIsInstance(playbook, list)
        play = playbook[0]
        self.assertEqual(play["hosts"], "interactive_linux_hosts")
        roles = [r["role"] if isinstance(r, dict) else r for r in play.get("roles", [])]
        self.assertIn("desktop-orca", roles)

    def test_windows_orca_is_present_and_unpinned_for_fleet_update(self):
        group_vars = _load_yaml(CLIENT / "inventories" / "group_vars" / "windows_docker_hosts.yml")
        apps = group_vars["windows_desktop_apps"]
        orca = [app for app in apps if app.get("winget_id") == "StablyAI.Orca"]
        self.assertEqual(len(orca), 1)
        self.assertNotIn("version", orca[0], "the winget fleet-update lane owns Orca upgrades")

    def test_windows_winget_template_honors_pinned_versions(self):
        template = (ANSIBLE / "playbooks" / "templates" / "install-desktop-apps.ps1.j2").read_text(encoding="utf-8")
        self.assertIn("'--version', $app.Version", template)

    def test_macos_orca_cask_remains_managed(self):
        homebrew = (ROOT / "shared" / "active" / "02-config" / "nix" / "darwin" / "modules" / "system" / "homebrew.nix").read_text(encoding="utf-8")
        self.assertIn('"stablyai/orca/orca"', homebrew)


class TestWindowsArgusPolicy(unittest.TestCase):
    """Argus fleet install coverage, version floor, and privacy defaults."""

    def test_system_app_is_version_gated_and_fleet_updated(self):
        group_vars = _load_yaml(CLIENT / "inventories" / "group_vars" / "windows_docker_hosts.yml")
        apps = group_vars["windows_system_apps"]
        argus = [app for app in apps if app.get("winget_id") == "Ray-lea.Argus"]
        self.assertEqual(len(argus), 1)
        self.assertEqual(argus[0]["min_windows_build"], 19045)
        self.assertNotIn("version", argus[0], "the winget fleet-update lane owns upgrades")
        self.assertNotIn("pin_version", argus[0], "Argus is not major-version pinned")

    def test_desktop_settings_disable_self_update_and_opt_in_surfaces(self):
        group_vars = _load_yaml(CLIENT / "inventories" / "group_vars" / "windows_docker_hosts.yml")
        apps = group_vars["windows_desktop_apps"]
        argus = [app for app in apps if app.get("requires_winget_id") == "Ray-lea.Argus"]
        self.assertEqual(len(argus), 1)
        entry = argus[0]
        self.assertEqual(entry["type"], "settings_only")
        self.assertEqual(entry["min_windows_build"], 19045)
        self.assertEqual(entry["settings_json_relative_path"], r"dev.argus.taskmanager\settings.json")
        self.assertEqual(
            entry["settings"],
            {
                "updateCheck": False,
                "updateNotify": False,
                "updateRoute": "direct",
                "kernelSensors": False,
                "aiAccess": False,
            },
        )

    def test_system_apps_use_interactive_elevated_winget_and_surface_failures(self):
        playbook = (ANSIBLE / "playbooks" / "bootstrap-windows-docker-host.yml").read_text(encoding="utf-8")
        template = (ANSIBLE / "playbooks" / "templates" / "install-system-apps.ps1.j2").read_text(encoding="utf-8")
        self.assertIn("system_apps_console_user", playbook)
        self.assertIn("InfrahubSystemAppsInstall", playbook)
        self.assertIn("-RunLevel Highest", playbook)
        self.assertIn("'--scope', 'machine'", template)
        self.assertIn("$failed = $true", template)
        self.assertIn("if ($failed) { exit 1 }", template)
        self.assertIn("0x8a15000f", template)

    def test_windows_app_templates_support_version_gates_and_settings_only(self):
        template_dir = ANSIBLE / "playbooks" / "templates"
        system_template = (template_dir / "install-system-apps.ps1.j2").read_text(encoding="utf-8")
        desktop_template = (template_dir / "install-desktop-apps.ps1.j2").read_text(encoding="utf-8")
        for template in (system_template, desktop_template):
            with self.subTest(template=template[:40]):
                self.assertIn("MinWindowsBuild", template)
                self.assertIn("requires Windows build", template)
        self.assertIn("settings_only", desktop_template)
        self.assertIn("RequiresWingetId", desktop_template)
        self.assertIn("Set-ConfiguredSettings", desktop_template)


class TestMacosBootCriticalPathPolicy(unittest.TestCase):
    """macOS boot/home/Library structure must never be redirected for cleaning."""

    def test_storage_cache_link_rejects_macos_and_protected_sources(self):
        tasks_path = ANSIBLE / "roles" / "storage-external-drive" / "tasks" / "cache-link.yml"
        tasks = _load_yaml(tasks_path)
        self.assertIsInstance(tasks, list)
        by_name = {task.get("name"): task for task in tasks if isinstance(task, dict)}

        macos_guard = by_name["Reject cache redirection on macOS"]
        macos_conditions = macos_guard["ansible.builtin.assert"]["that"]
        self.assertIn('ansible_facts[\'distribution\'] != "MacOSX"', macos_conditions)

        source_guard = by_name["Reject protected or whole-cache source paths"]
        source_conditions = "\n".join(source_guard["ansible.builtin.assert"]["that"])
        for pattern in (
            r"^/Users(/|$)",
            r"^/Library(/|$)",
            r"^/System(/|$)",
            r"^/private(/|$)",
            r"^/root/\.cache/?$",
            r"^/home/[^/]+/\.cache/?$",
        ):
            with self.subTest(pattern=pattern):
                self.assertIn(pattern, source_conditions)

    def test_configure_macos_fails_on_unsafe_boot_critical_structure(self):
        playbook_path = ANSIBLE / "playbooks" / "configure-macos-host.yml"
        playbook = _load_yaml(playbook_path)
        self.assertIsInstance(playbook, list)
        pre_tasks = playbook[0].get("pre_tasks", [])
        by_name = {task.get("name"): task for task in pre_tasks if isinstance(task, dict)}

        scan = by_name["Detect unsafe symlinks in boot-critical macOS paths"]
        script_name = "audit-macos-boot-critical-paths.sh"
        self.assertEqual(scan["ansible.builtin.script"], script_name)
        script_bytes = (ANSIBLE / "playbooks" / "files" / script_name).read_bytes()
        self.assertNotIn(b"\r", script_bytes, "the transferred macOS shell script must use LF line endings")
        script = script_bytes.decode("utf-8")
        for critical_path in (
            "/System",
            "/System/Applications",
            "/System/Cryptexes",
            "/System/DriverKit",
            "/System/KernelKit",
            "/System/Volumes",
            "/System/Volumes/Data",
            "/System/Volumes/Preboot",
            "/System/Volumes/VM",
            "/System/Library",
            "/System/Library/CoreServices",
            "/System/Library/Frameworks",
            "/System/Library/PrivateFrameworks",
            "/System/Library/Extensions",
            "/System/Library/Caches",
            "/usr",
            "/usr/bin",
            "/usr/sbin",
            "/usr/lib",
            "/usr/libexec",
            "/usr/local",
            "/usr/share",
            "/usr/standalone",
            "/bin",
            "/sbin",
            "/Applications",
            "/Library",
            "/private",
            "/private/etc",
            "/private/var",
            "/private/var/db",
            "/private/var/empty",
            "/private/var/folders",
            "/private/var/log",
            "/private/var/root",
            "/private/var/run",
            "/private/var/tmp",
            "/private/var/vm",
            "/private/tmp",
            "/Volumes",
            "/Users",
            "/Users/Shared",
        ):
            with self.subTest(critical_path=critical_path):
                self.assertIn(f'"{critical_path}"', script)
        for standard_home_path in (
            "Applications",
            "Desktop",
            "Documents",
            "Downloads",
            "Library",
            "Movies",
            "Music",
            "Pictures",
            "Public",
            "Sites",
            ".ssh",
        ):
            with self.subTest(standard_home_path=standard_home_path):
                self.assertIn(f'"{standard_home_path}"', script)

        self.assertIn('for system_child in "$system_root"/*; do', script)
        self.assertIn('for usr_child in /usr/*; do', script)
        self.assertIn('report_expected_symlink "/etc" "private/etc"', script)
        self.assertIn('report_expected_symlink "/var" "private/var"', script)
        self.assertIn('report_expected_symlink "/tmp" "private/tmp"', script)
        self.assertIn('../private/var/select/X11', script)
        self.assertIn('for library_child in "$library_root"/*; do', script)
        self.assertIn('for library_child in "$home"/Library/*; do', script)
        self.assertIn('../../Library/User Template', script)
        self.assertIn("/usr/bin/stat", script)
        self.assertIn("/usr/bin/readlink", script)
        self.assertNotIn("$(readlink", script)
        self.assertIn("MISSING_CRITICAL", script)
        self.assertIn("UNINSPECTABLE", script)
        self.assertIs(scan.get("become"), True)
        self.assertIs(scan.get("changed_when"), False)
        self.assertIs(scan.get("failed_when"), False)
        self.assertIn("macos-boot-critical-paths", scan.get("tags", []))

        assertion = by_name["Fail when boot-critical macOS paths are unsafe"]
        conditions = assertion["ansible.builtin.assert"]["that"]
        self.assertIn("macos_symlinked_protected_home_paths.rc == 0", conditions)
        self.assertIn("macos_symlinked_protected_home_paths.stdout_lines | length == 0", conditions)
        self.assertIn("macos-boot-critical-paths", assertion.get("tags", []))

    def test_owner_rule_forbids_macos_boot_home_library_relocation(self):
        agents_text = (ROOT / "AGENTS.md").read_text(encoding="utf-8")
        self.assertIn("macOS Boot/Home Library Disk-Cleaning Boundaries (Owner Rule)", agents_text)
        self.assertIn("must never move, rename, delete, replace, bind-mount, or", agents_text)
        self.assertIn("every direct child of `/Library`, `/System/Library`, and each user's", agents_text)
        self.assertIn("Apple's own standard", agents_text)
        self.assertIn("firmlinks or compatibility links such as `/etc`, `/var`, `/tmp`,", agents_text)
        self.assertIn("`/usr/X11`, and `/System/Cryptexes/*` are not relocation precedent", agents_text)
        self.assertIn("Never redirect a whole macOS cache root such as", agents_text)


class TestOpenwrtInternetValidationPolicy(unittest.TestCase):
    """OpenWrt validation must prove real outbound Internet reachability."""

    def test_validate_openwrt_includes_icmp_dns_and_https_probes(self):
        playbook_path = ANSIBLE / "playbooks" / "validate-openwrt.yml"
        playbook = _load_yaml(playbook_path)
        self.assertIsInstance(playbook, list)
        tasks = []
        for play in playbook:
            tasks.extend(play.get("tasks", []))
        names = {task.get("name", "") for task in tasks if isinstance(task, dict)}
        self.assertIn("Internet ICMP reachability", names)
        self.assertIn("Internet DNS resolution", names)
        self.assertIn("Internet HTTPS reachability", names)

        text = playbook_path.read_text(encoding="utf-8")
        self.assertIn("- networks.yml", text)
        self.assertIn("infra_network_internet_probe_ipv4", text)
        self.assertIn("infra_network_internet_probe_dns_name", text)
        self.assertIn("infra_network_internet_probe_https_url", text)

    def test_internet_probe_vars_are_schema_defined(self):
        networks = _load_yaml(ANSIBLE / "infrastructure" / "networks.yml")
        self.assertIsInstance(networks, dict)
        for key in (
            "infra_network_internet_probe_ipv4",
            "infra_network_internet_probe_dns_name",
            "infra_network_internet_probe_https_url",
        ):
            with self.subTest(var=key):
                self.assertTrue(networks.get(key), f"{key} missing or empty")


class TestInfraVarIntegrity(unittest.TestCase):
    """Cross-checks on the tailnet IP vars the A records depend on."""

    def test_cloud_server_tailscale_ip_is_valid(self):
        """infra_tailscale_ip_cloud_server must be a non-empty IPv4 literal
        in the resolved client config (shared default is intentionally "").
        """
        val = None
        # Shared defaults first, client overrides last (client wins).
        for d in (ANSIBLE / "infrastructure", CLIENT / "infrastructure"):
            for f in sorted(d.rglob("*.yml")):
                doc = _load_yaml(f)
                if isinstance(doc, dict) and "infra_tailscale_ip_cloud_server" in doc:
                    val = doc["infra_tailscale_ip_cloud_server"]
        self.assertIsNotNone(val, "infra_tailscale_ip_cloud_server defined nowhere")
        self.assertTrue(
            IPV4.match(str(val)),
            f"infra_tailscale_ip_cloud_server={val!r} is not a valid IPv4 "
            "address — set it in the client's infrastructure/domains.yml",
        )


if __name__ == "__main__":
    unittest.main()
