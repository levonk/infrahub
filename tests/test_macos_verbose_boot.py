"""Unit tests for the macOS verbose-boot safety helpers."""

import importlib.util
import plistlib
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "shared" / "active" / "02-config" / "ansible" / "roles" / "macos-verbose-boot" / "files" / "ensure_verbose_boot.py"

spec = importlib.util.spec_from_file_location("ensure_verbose_boot", SCRIPT)
verbose_boot = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verbose_boot)


def sample_oclp_config():
    return {
        "NVRAM": {
            "Add": {
                verbose_boot.APPLE_BOOT_GUID: {
                    "boot-args": "keepsyms=1 debug=0x100",
                },
                verbose_boot.OC_VENDOR_GUID: {
                    "OCLP-Version": "test",
                },
            },
            "Delete": {
                verbose_boot.APPLE_BOOT_GUID: ["boot-args"],
            },
        }
    }


class TestVerboseBootArgs(unittest.TestCase):
    def test_detects_only_the_exact_verbose_token(self):
        self.assertFalse(verbose_boot.has_verbose_arg(""))
        self.assertFalse(verbose_boot.has_verbose_arg("-vd debug=0x100"))
        self.assertTrue(verbose_boot.has_verbose_arg("-v"))
        self.assertTrue(verbose_boot.has_verbose_arg("keepsyms=1 -v debug=0x100"))

    def test_append_verbose_preserves_existing_arguments(self):
        self.assertEqual(
            verbose_boot.append_verbose_arg("keepsyms=1 debug=0x100"),
            "keepsyms=1 debug=0x100 -v",
        )
        self.assertEqual(verbose_boot.append_verbose_arg("-v"), "-v")


    def test_xml_nvram_data_values_are_decoded_like_oclp(self):
        xml = plistlib.dumps(
            {
                "boot-args": b"keepsyms=1 debug=0x100\0",
                verbose_boot.OC_VENDOR_GUID + ":boot-path": (
                    b"PciRoot(0x0)/HD(1,GPT,C0778F23-3765-4C8E-9BFA-D60C839E7D2D,0x28,0x64000)/"
                    b"\\EFI\\OC\\OpenCore.efi\0"
                ),
            }
        ).decode("utf-8")
        proc = types.SimpleNamespace(returncode=0, stdout=xml, stderr="")
        verbose_boot._NVRAM_XML_CACHE = None
        with mock.patch.object(verbose_boot, "run_command", return_value=proc):
            self.assertEqual(verbose_boot.read_native_boot_args(), "keepsyms=1 debug=0x100")
            self.assertIn("PciRoot", verbose_boot.oclp_nvram_value("boot-path"))
        verbose_boot._NVRAM_XML_CACHE = None

    def test_extracts_gpt_uuid_from_opencore_device_path(self):
        device_path = (
            "PciRoot(0x0)/Pci(0x1A,0x7)/USB(0x2,0x0)/"
            "HD(1,GPT,C0778F23-3765-4C8E-9BFA-D60C839E7D2D,0x28,0x64000)/"
            "EFI\\OC\\OpenCore.efi"
        )
        self.assertEqual(
            verbose_boot.partition_uuid_from_device_path(device_path),
            "C0778F23-3765-4C8E-9BFA-D60C839E7D2D",
        )
        self.assertIsNone(verbose_boot.partition_uuid_from_device_path("PciRoot(0x0)/\\EFI\\OC\\OpenCore.efi"))


class TestOpenCoreConfigSafety(unittest.TestCase):
    def test_accepts_expected_oclp_nvram_layout(self):
        self.assertEqual(
            verbose_boot.validate_oclp_config(sample_oclp_config()),
            "keepsyms=1 debug=0x100",
        )

    def test_rejects_add_without_delete_because_it_is_not_deterministic(self):
        config = sample_oclp_config()
        config["NVRAM"]["Delete"][verbose_boot.APPLE_BOOT_GUID] = []
        with self.assertRaises(verbose_boot.BootConfigError):
            verbose_boot.validate_oclp_config(config)

    def test_rejects_non_oclp_open_core_config(self):
        config = sample_oclp_config()
        del config["NVRAM"]["Add"][verbose_boot.OC_VENDOR_GUID]
        with self.assertRaises(verbose_boot.BootConfigError):
            verbose_boot.validate_oclp_config(config)

    def test_update_config_appends_verbose_and_writes_backup(self):
        with tempfile.TemporaryDirectory() as tmp:
            config_path = Path(tmp) / "config.plist"
            with config_path.open("wb") as handle:
                plistlib.dump(sample_oclp_config(), handle)

            with mock.patch.object(verbose_boot, "run_command", return_value=object()):
                changed = verbose_boot.update_config_plist(config_path, check_mode=False)

            self.assertTrue(changed)
            self.assertTrue(config_path.with_name("config.plist.pre-verbose-boot").exists())
            with config_path.open("rb") as handle:
                updated = plistlib.load(handle)
            boot_args = updated["NVRAM"]["Add"][verbose_boot.APPLE_BOOT_GUID]["boot-args"]
            self.assertEqual(boot_args, "keepsyms=1 debug=0x100 -v")

    def test_update_config_check_mode_reports_change_without_writing(self):
        with tempfile.TemporaryDirectory() as tmp:
            config_path = Path(tmp) / "config.plist"
            with config_path.open("wb") as handle:
                plistlib.dump(sample_oclp_config(), handle)
            original = config_path.read_bytes()

            self.assertTrue(verbose_boot.update_config_plist(config_path, check_mode=True))

            self.assertEqual(config_path.read_bytes(), original)
            self.assertFalse(config_path.with_name("config.plist.pre-verbose-boot").exists())

    def test_update_config_is_idempotent(self):
        config = sample_oclp_config()
        config["NVRAM"]["Add"][verbose_boot.APPLE_BOOT_GUID]["boot-args"] += " -v"
        with tempfile.TemporaryDirectory() as tmp:
            config_path = Path(tmp) / "config.plist"
            with config_path.open("wb") as handle:
                plistlib.dump(config, handle)
            self.assertFalse(verbose_boot.update_config_plist(config_path, check_mode=True))


class TestArchitecturePolicy(unittest.TestCase):
    def test_apple_silicon_is_always_skipped_without_nvram_access(self):
        with mock.patch.object(verbose_boot.platform, "machine", return_value="arm64"):
            payload = verbose_boot.ensure_verbose("auto", check_mode=False)
        self.assertEqual(payload["status"], "skipped")
        self.assertFalse(payload["changed"])
        self.assertEqual(payload["method"], "apple-silicon")

    def test_auto_detects_oclp_and_uses_the_booted_efi_path(self):
        def fake_oclp_value(name):
            return "present" if name == "OCLP-Version" else None

        with mock.patch.object(verbose_boot.platform, "machine", return_value="x86_64"), \
             mock.patch.object(verbose_boot, "oclp_nvram_value", side_effect=fake_oclp_value), \
             mock.patch.object(verbose_boot, "write_opencore_verbose", return_value=(False, False, "disk0s1", [])):
            payload = verbose_boot.ensure_verbose("auto", check_mode=True)

        self.assertEqual(payload["method"], "opencore-efi")
        self.assertEqual(payload["status"], "ok")

    def test_auto_detects_native_intel_when_oclp_is_absent(self):
        with mock.patch.object(verbose_boot.platform, "machine", return_value="x86_64"), \
             mock.patch.object(verbose_boot, "oclp_nvram_value", return_value=None), \
             mock.patch.object(verbose_boot, "write_native_verbose", return_value=False):
            payload = verbose_boot.ensure_verbose("auto", check_mode=True)

        self.assertEqual(payload["method"], "native-nvram")
        self.assertEqual(payload["status"], "ok")

    def test_native_declarations_are_rejected_when_oclp_is_active(self):
        def fake_oclp_value(name):
            return "present" if name == "OCLP-Version" else None

        with mock.patch.object(verbose_boot.platform, "machine", return_value="x86_64"), \
             mock.patch.object(verbose_boot, "oclp_nvram_value", side_effect=fake_oclp_value):
            with self.assertRaises(verbose_boot.BootConfigError):
                verbose_boot.ensure_verbose("native-nvram", check_mode=True)


if __name__ == "__main__":
    unittest.main()
