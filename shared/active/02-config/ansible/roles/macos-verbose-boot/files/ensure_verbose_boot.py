#!/usr/bin/python3
"""Ensure macOS verbose boot (`-v`) using the safe mechanism for this boot architecture."""

import argparse
import json
import os
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

APPLE_BOOT_GUID = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
OC_VENDOR_GUID = "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102"
OCLP_SETTINGS = Path("/Users/Shared/.com.dortania.opencore-legacy-patcher.plist")
NVRAM = "/usr/sbin/nvram"
DISKUTIL = "/usr/sbin/diskutil"
PLUTIL = "/usr/bin/plutil"
VERBOSE_RE = re.compile(r"(?<!\S)-v(?!\S)")
_NVRAM_XML_CACHE = None
GPT_UUID_RE = re.compile(
    r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-"
    r"[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"
)


class BootConfigError(Exception):
    pass


def run_command(args, check=True):
    proc = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if check and proc.returncode != 0:
        detail = proc.stderr.strip() or proc.stdout.strip() or "unknown error"
        raise BootConfigError("{} failed: {}".format(" ".join(args), detail))
    return proc


def has_verbose_arg(boot_args):
    return bool(VERBOSE_RE.search(boot_args or ""))


def append_verbose_arg(boot_args):
    current = (boot_args or "").strip()
    if has_verbose_arg(current):
        return current
    return "{} -v".format(current).strip()


def partition_uuid_from_device_path(device_path):
    if not device_path:
        return None
    match = GPT_UUID_RE.search(device_path)
    return match.group(0) if match else None


def decode_nvram_value(value):
    """Decode an nvram -x -p value to text.

    The XML representation uses <data> for many firmware strings (including
    OpenCore's vendor variables), so the plain `nvram name` output is not a
    reliable machine interface. OCLP itself reads IODeviceTree:/options and
    strips trailing NULs before UTF-8 decoding; mirror that behavior here.
    """
    if value is None:
        return None
    if isinstance(value, bytes):
        try:
            return value.strip(b"\0").decode("utf-8")
        except UnicodeDecodeError:
            return None
    if isinstance(value, str):
        return value.strip("\0")
    return str(value)


def read_nvram_xml(refresh=False):
    global _NVRAM_XML_CACHE
    if _NVRAM_XML_CACHE is not None and not refresh:
        return _NVRAM_XML_CACHE
    proc = run_command([NVRAM, "-x", "-p"], check=False)
    if proc.returncode != 0:
        detail = proc.stderr.strip() or proc.stdout.strip() or "unknown error"
        raise BootConfigError("unable to read NVRAM XML representation: {}".format(detail))
    try:
        values = plistlib.loads(proc.stdout.encode("utf-8"))
    except Exception as exc:
        raise BootConfigError("unable to parse NVRAM XML representation: {}".format(exc))
    if not isinstance(values, dict):
        raise BootConfigError("NVRAM XML representation is not a dictionary")
    _NVRAM_XML_CACHE = values
    return values


def read_nvram_value(variable):
    return decode_nvram_value(read_nvram_xml().get(variable))


def read_native_boot_args():
    return read_nvram_value("boot-args") or ""


def atomic_write_plist(path, plist):
    fd, temp_name = tempfile.mkstemp(prefix=".{}.tmp.".format(path.name), dir=str(path.parent))
    temp_path = Path(temp_name)
    try:
        with os.fdopen(fd, "wb") as handle:
            plistlib.dump(plist, handle, sort_keys=True)
            handle.flush()
            os.fsync(handle.fileno())
        run_command([PLUTIL, "-lint", str(temp_path)])
        if path.exists():
            try:
                shutil.copymode(str(path), str(temp_path))
                original_stat = path.stat()
                os.chown(str(temp_path), original_stat.st_uid, original_stat.st_gid)
            except OSError:
                pass
        os.replace(str(temp_path), str(path))
        try:
            directory_fd = os.open(str(path.parent), os.O_RDONLY)
            try:
                os.fsync(directory_fd)
            finally:
                os.close(directory_fd)
        except OSError:
            pass
    except Exception:
        try:
            temp_path.unlink()
        except OSError:
            pass
        raise


def write_native_verbose(check_mode):
    current = read_native_boot_args()
    if has_verbose_arg(current):
        return False
    desired = append_verbose_arg(current)
    if not check_mode:
        proc = run_command([NVRAM, "boot-args={}".format(desired)], check=False)
        if proc.returncode != 0:
            detail = proc.stderr.strip() or proc.stdout.strip() or "unknown error"
            raise BootConfigError(
                "macOS rejected the boot-args write ({}). SIP or boot-arg restrictions are blocking "
                "even the benign -v argument; no SIP weakening was attempted.".format(detail)
            )
        verified = decode_nvram_value(read_nvram_xml(refresh=True).get("boot-args")) or ""
        if not has_verbose_arg(verified):
            raise BootConfigError("boot-args write completed but verification did not contain -v")
    return True


def oclp_nvram_value(name):
    return read_nvram_value("{}:{}".format(OC_VENDOR_GUID, name))


def booted_oc_partition():
    boot_path = oclp_nvram_value("boot-path")
    uuid = partition_uuid_from_device_path(boot_path)
    if not uuid:
        raise BootConfigError(
            "OpenCore is present, but its boot-path did not expose a GPT partition UUID. "
            "Refusing to guess which EFI partition is active."
        )
    proc = run_command([DISKUTIL, "info", "-plist", uuid], check=False)
    if proc.returncode != 0:
        raise BootConfigError("diskutil could not resolve the booted OpenCore EFI partition UUID")
    try:
        info = plistlib.loads(proc.stdout.encode())
    except Exception as exc:
        raise BootConfigError("diskutil returned an unreadable plist for the booted EFI partition: {}".format(exc))
    identifier = info.get("DeviceIdentifier")
    if not identifier:
        raise BootConfigError("diskutil did not report a DeviceIdentifier for the booted EFI partition")
    return identifier


def disk_info(identifier):
    proc = run_command([DISKUTIL, "info", "-plist", identifier])
    try:
        return plistlib.loads(proc.stdout.encode())
    except Exception as exc:
        raise BootConfigError("diskutil returned an unreadable plist for {}: {}".format(identifier, exc))


def mount_partition(identifier):
    info = disk_info(identifier)
    mount_point = info.get("MountPoint") or ""
    if mount_point:
        return Path(mount_point), False
    run_command([DISKUTIL, "mount", identifier])
    info = disk_info(identifier)
    mount_point = info.get("MountPoint") or ""
    if not mount_point:
        raise BootConfigError("{} mounted successfully but no mount point was reported".format(identifier))
    return Path(mount_point), True


def unmount_partition(identifier, mount_point):
    proc = run_command([DISKUTIL, "unmount", str(mount_point)], check=False)
    if proc.returncode != 0:
        proc = run_command([DISKUTIL, "unmount", identifier], check=False)
    return proc.returncode == 0, (proc.stderr.strip() or proc.stdout.strip())


def validate_oclp_config(config):
    try:
        nvram = config["NVRAM"]
        add = nvram["Add"]
        apple_boot = add[APPLE_BOOT_GUID]
        boot_args = apple_boot["boot-args"]
    except (KeyError, TypeError):
        raise BootConfigError(
            "OpenCore config.plist does not have the expected NVRAM/Add/{}/boot-args string; "
            "refusing automatic modification.".format(APPLE_BOOT_GUID)
        )
    if not isinstance(boot_args, str):
        raise BootConfigError("OpenCore boot-args is not a string; refusing automatic modification")

    delete = nvram.get("Delete", {}).get(APPLE_BOOT_GUID, [])
    if "boot-args" not in delete:
        raise BootConfigError(
            "OpenCore config.plist does not delete boot-args before Add. Because Add only supplies "
            "defaults when the variable is absent, automatic modification would not be reliable; refusing."
        )

    oc_vendor = add.get(OC_VENDOR_GUID, {})
    if "OCLP-Version" not in oc_vendor and "OCLP-Model" not in oc_vendor:
        raise BootConfigError(
            "OpenCore config.plist lacks OCLP identity variables. Refusing to treat it as an OCLP-managed EFI."
        )
    return boot_args


def update_config_plist(config_path, check_mode):
    try:
        with config_path.open("rb") as handle:
            config = plistlib.load(handle)
    except Exception as exc:
        raise BootConfigError("unable to parse {} as a plist: {}".format(config_path, exc))

    current = validate_oclp_config(config)
    if has_verbose_arg(current):
        return False

    apple_boot = config["NVRAM"]["Add"][APPLE_BOOT_GUID]
    apple_boot["boot-args"] = append_verbose_arg(current)

    if not check_mode:
        backup_path = config_path.with_name("config.plist.pre-verbose-boot")
        if not backup_path.exists():
            shutil.copy2(str(config_path), str(backup_path))
        atomic_write_plist(config_path, config)

        with config_path.open("rb") as handle:
            verified = plistlib.load(handle)
        verified_args = validate_oclp_config(verified)
        if not has_verbose_arg(verified_args):
            raise BootConfigError("config.plist write completed but verification did not contain -v")
    return True


def update_oclp_gui_setting(check_mode):
    if not OCLP_SETTINGS.exists():
        return False

    try:
        with OCLP_SETTINGS.open("rb") as handle:
            plist = plistlib.load(handle)
    except Exception as exc:
        raise BootConfigError("unable to parse OCLP global settings plist: {}".format(exc))
    if not isinstance(plist, dict):
        raise BootConfigError("OCLP global settings plist is not a dictionary")

    key = "GUI:verbose_debug"
    if plist.get(key) is True:
        return False
    plist[key] = True
    if not check_mode:
        atomic_write_plist(OCLP_SETTINGS, plist)
        with OCLP_SETTINGS.open("rb") as handle:
            verified = plistlib.load(handle)
        if verified.get(key) is not True:
            raise BootConfigError("OCLP global settings write completed but GUI:verbose_debug was not preserved")
    return True


def write_opencore_verbose(check_mode):
    partition = booted_oc_partition()
    mount_point, mounted_here = mount_partition(partition)
    warnings = []
    try:
        config_path = mount_point / "EFI" / "OC" / "config.plist"
        if not config_path.exists():
            raise BootConfigError(
                "The booted OpenCore EFI partition ({}) does not contain EFI/OC/config.plist; refusing.".format(partition)
            )
        config_changed = update_config_plist(config_path, check_mode)
    finally:
        if mounted_here:
            unmounted, detail = unmount_partition(partition, mount_point)
            if not unmounted:
                warnings.append("EFI remained mounted after inspection: {}".format(detail))

    settings_changed = update_oclp_gui_setting(check_mode)
    return config_changed, settings_changed, partition, warnings


def result(status, changed, method, message, **details):
    payload = {
        "status": status,
        "changed": bool(changed),
        "method": method,
        "message": message,
    }
    if details:
        payload["details"] = details
    return payload


def ensure_verbose(method, check_mode):
    arch = platform.machine().lower()
    if arch in ("arm64", "aarch64"):
        return result(
            "skipped",
            False,
            "apple-silicon",
            "Apple Silicon filters boot-args through signed boot policy; -v is not enabled and no NVRAM write was attempted.",
        )

    if method == "skip":
        return result("skipped", False, "skip", "Verbose boot is explicitly disabled for this host.")

    oclp_present = bool(oclp_nvram_value("OCLP-Version") or oclp_nvram_value("boot-path"))
    if method == "auto":
        method = "opencore-efi" if oclp_present else "native-nvram"

    if method == "opencore-efi" and not oclp_present:
        raise BootConfigError(
            "Host is declared opencore-efi, but no OCLP NVRAM identity was detected. Refusing to guess."
        )
    if method == "native-nvram" and oclp_present:
        raise BootConfigError(
            "Host is declared native-nvram, but OCLP is active. OpenCore rewrites boot-args every boot; "
            "refusing an ineffective NVRAM write."
        )

    if method == "native-nvram":
        changed = write_native_verbose(check_mode)
        return result(
            "ok",
            changed,
            method,
            "Native Intel verbose boot is configured in NVRAM." if changed else "Native Intel verbose boot is already configured.",
            reboot_required=changed,
        )

    if method == "opencore-efi":
        config_changed, settings_changed, partition, warnings = write_opencore_verbose(check_mode)
        changed = config_changed or settings_changed
        return result(
            "ok",
            changed,
            method,
            "OpenCore verbose boot is configured in the booted EFI." if config_changed else "OpenCore verbose boot is already configured.",
            reboot_required=config_changed,
            partition=partition,
            oclp_gui_setting_updated=settings_changed,
            warnings=warnings,
        )

    raise BootConfigError("unsupported verbose boot method: {}".format(method))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--method", choices=["auto", "native-nvram", "opencore-efi", "skip"], default="auto")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()

    try:
        payload = ensure_verbose(args.method, args.check)
        print(json.dumps(payload, sort_keys=True))
        return 0
    except BootConfigError as exc:
        print(json.dumps(result("error", False, args.method, str(exc)), sort_keys=True))
        return 1
    except Exception as exc:
        print(json.dumps(result("error", False, args.method, "unexpected error: {}".format(exc)), sort_keys=True))
        return 1


if __name__ == "__main__":
    sys.exit(main())
