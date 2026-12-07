# net-openwrt

Manages UCI configuration for the OpenWrt access points (Linksys WHW01 /
Velop VLP01, IPQ4019, ath10k wireless).

## ath10k wedge mitigation context (2026-12)

This role carries three countermeasures against the ath10k/IPQ4019 WMI wedge
investigated in `analysis/network/ath10k-ipq4019-wmi-wedge/` on devdisk.
Terminology without acronyms:

- **ath10k**: the Linux driver for the Qualcomm Wi-Fi chips in these routers.
- **ath10k-ct / "CT fork"**: a modified copy of that driver maintained by
  Candela Technologies (a network-testing company), which OpenWrt ships by
  default instead of the official kernel version. Patches written for the
  official driver often do not apply to the Candela copy without rework.
- **WMI**: the command protocol the driver uses to talk to the wireless
  firmware. The wedge is the firmware stopping answering those commands.
- **BSS**: one virtual access-point interface (one SSID instance). These
  routers run 4-5 each, which multiplies every per-BSS firmware operation.

The countermeasures, and when each can be retired:

1. **Channel pinning** (UCI wireless config, client-side variables): avoids
   channel-scanning churn. Permanent — no reason to revert.
2. **Wireless wedge watchdog** (`wireless-watchdog.sh.j2` + cron): detects
   the wedge signature in logs or persistent mesh-backhaul isolation, captures
   evidence, sends a best-effort ntfy alert when configured, queues a
   boot-time recovery alert before rebooting, and reboots cleanly when the
   relevant action is enabled. The ntfy topic URL is a
   capability secret: keep it in the client vault and let the role deploy it
   as a root-only curl config. Keep the watchdog until the upstream ath10k
   recovery patch series ("wifi: ath10k: fix recovery and WEDGED failure
   handling", Dec 2026) lands in an OpenWrt release AND is confirmed
   effective on this hardware — then it becomes a harmless safety net;
   removal optional.
3. **ath10k boot-time debug instrumentation** (`ath10k-debug.init.j2`):
   preserves firmware/WMI diagnostics so the next wedge (if any) yields
   upstream-reportable evidence instead of an overwritten log ring. Remove
   once the wedge is confirmed fixed upstream.
4. **BSS Load cadence knobs** (`bss_load_update_period` /
   `chan_util_avg_period`): currently unused — see the extended comment in
   `defaults/main.yml` for valid ranges, the 2026-12-02 outage caused by an
   out-of-range value, and why the patched hostapd build is the preferred
   mitigation. Emergency fallback: setting `bss_load_update_period: "0"`
   disables the periodic firmware bursts entirely.

## Validation layering (do not bypass)

- Static render check: `check-openwrt-render.yml` (offline, commit-time).
- Semantic range validation: the assert block at the top of
  `tasks/configure.yml` mirrors hostapd's own input validation, because
  hostapd parse failure takes down every BSS with no fault isolation
  (2026-12-02 total-outage incident). Update the asserts and the range docs
  in `defaults/main.yml` together.
- Runtime validation: `validate-openwrt.yml` post-deploy.

## Wireless-change application

Wireless config changes notify the reboot handler rather than `wifi` reload:
on this hardware `wifi` reloads degrade radios and, on a wedged driver,
crashed the entire router (2026-12-02 test). Clean reboots are reliable
(~105s).
