# D-Link DPN-FX3060V (B1) — Path A Architecture (OpenWrt 25.12 Hybrid)

## 1. Purpose

Path A delivers a fully functional **OpenWrt 25.12.6 (`armsr/armv8`) + LuCI** management OS on **Bank 1 (`ubi_r1`)** while keeping:

- **Untouched stock `DPN-FX3060V_V2.0.2` on Bank 0 (`ubi_r0`)** as an instant hardware fallback;
- **Stock Linux `5.10.70` kernel, DTB, and hardware drivers** (`ca-ne`, `ca-rtk`, `fc_8277c`, `rtl8221b` 2.5GbE PHY, `extGphy`, `rtk_wifi6` `RTL8852CE` + `RTL8192XBE`, optional GPON/OMCI/VoIP) working from boot 1;
- **Built-in Path B stepping stones** (`uci set fx3060.vendor.mode=drivers_only` staging mode + `/usr/sbin/pathb-capture` recon tool) so we can transition methodically from Path A to Path B without risking bricking or blind guesswork.

## 2. Dual-Userland Layout (Musl Host + Stock `/rtk` Chroot)

OpenWrt 25.12 uses **musl** (`ld-musl-aarch64.so.1`) while the stock Realtek rootfs uses **glibc 2.30** (`ld-linux-aarch64.so.1`). The stock rootfs is placed intact inside `/rtk` and executed via `/usr/libexec/rtk/run` (`chroot /rtk` with stock BusyBox `PATH=/sbin:/usr/sbin:/bin:/usr/bin:/etc/scripts` and `procd` flock fd `1000` closed).

Kernel threads resolve file paths against PID 1's root filesystem, so build-time symlinks mirror the vendor paths drivers open directly:

| Host Path | Target | Consumer |
|---|---|---|
| `/lib/firmware` | `/rtk/lib/firmware` | `cfg80211` (`regulatory.db`) & firmware loader |
| `/etc/serdes` | `/rtk/etc/serdes` | Cortina/Realtek SerDes tables (`p6_serdes_*`, `pon_serdes_*`) |
| `/etc/conf` | `/rtk/etc/conf` | `rtk_wifi6.ko` RF calibration (`rtl8852ce/RFE54`, `rtl8192xbe/RFE54`) |
| `/config` | `/rtk/var/config` | `libscfg.ko` / `ca-ne.ko` (`/config/scfg.txt`) |
| `/lib/modules/5.10.70` | `/rtk/lib/modules/5.10.70` | `modprobe` / module tooling |

## 3. Solving B1's 25.1 MiB `ubi_r1` Constraint

Unlike Hardware Revision A1 (70 MiB `ubi_r0`/`ubi_r1`), Hardware Revision **B1 (`V2.0.2`)** allocates **207 LEBs = `26,284,032` bytes (25.07 MiB)** for each rootfs bank while leaving **788 LEBs (95.4 MiB)** unallocated on `ubi0`.

To avoid risky UBI volume resizing on factory flash:

- `openwrt-b1` packs the combined OpenWrt 25.12.6 + LuCI + `/rtk` rootfs with **SquashFS XZ 256 KiB blocks (`-b 262144`)**, proven on Realtek Taurus Linux `5.10.70` (`CONFIG_SQUASHFS_XZ=y`), fitting at **22.50 MiB (`23,597,056` bytes)** with **2.56 MiB (`2,686,976` bytes) spare headroom** inside untouched `ubi_r1` (configurable up to `1048576` for an extra ~1.7 MiB if needed).
- `scripts/assemble.sh` strictly enforces `size <= 26,284,032` bytes and normalizes POSIX permissions (preventing Windows/NTFS `0707` directory bits from leaking into the image) before packing firmware images.
- First-boot preinit `75_fx3060_rootfs_data` creates `rootfs_data` at explicit **UBI volume ID `120`** (preventing gluebi `mtdblock8` / `root=31:8` and `mtdblock11` / `root=31:11` from shifting) and caps it at **32 MiB**, keeping ~60 MiB of free PEBs untouched on `ubi0` for future Path B work.

## 4. Boot Sequence & Safety Invariants

1. **Preinit & Console:**
   - `/etc/inittab`: clean `ttyS0::askfirst:/usr/libexec/login.sh` UART console (no `armsr` `ttyAMA0` noise).
   - `01_fx3060_sysinfo`: writes `dlink,dpn-fx3060v-b1` / `D-Link DPN-FX3060V (B1)` to `/tmp/sysinfo/`.
   - `03_fx3060_bootenv`: creates `/var/run` for `/rtk/bin/nv`'s `/var/run/rtknv.lock` and reconciles `sw_tryactive=2` and `sw_active=<running bank>` (working around Taurus U-Boot's non-persisting `saveenv` during trial boot, while never overwriting an empty `sw_active`).
   - `75_fx3060_rootfs_data`: creates/mounts/wipes UBIFS `rootfs_data` (vol ID 120, max 32 MiB) and extracts any kept `.fx3060_keep.tgz` to `/tmp/sysupgrade.tar` before `80_mount_root`.
2. **`S11rtk-vendor` (procd):**
   - Mounts `/rtk/{proc,sys,dev,var,run}` and sets `/proc/sys/kernel/modprobe` to `/usr/libexec/rtk/modprobe`.
   - **`vendor.mode=full` (default):**
     - Runs patched stock `rc0..rc9` (`rc2`, `rc3`) **synchronously** with `net.ipv6.conf.default.disable_ipv6=1` so `ca_ne` finishes probing before any interface sends IPv6 MLD frames.
     - Starts `/usr/libexec/rtk/logrelay` (`ucode-mod-socket`), forwarding vendor syslog from `/rtk/var/slg` (patched into stock `libc.so.6`) to OpenWrt `/dev/log` at severity `<= 5` (`notice`).
     - Runs patched stock `rc10..rc63` (`rc10..rc35`, including `fw_loaded.sh` which commits trial boots) in the background, with `ccom_linkkit` (Alibaba Cloud IoT) neutered, `rtk_watchdog` disabled (`procd` feeds `/dev/watchdog0`), `inetd` SSH disabled (`dropbear` owns port 22), `uhttpd` HTTPS disabled (avoiding port 443 collision with `boa`), `sysntpd` + `packet_steering` disabled (owned by stock `vsntp` + `rps.sh`), and `boa` moved to port 8080 (`uhttpd`/LuCI owns port 80).
     - Links `/tmp/resolv.conf -> /rtk/var/resolv.conf` so OpenWrt host utilities (`apk`, `uclient-fetch`) share stock DNS resolution.
   - **`vendor.mode=drivers_only` (Path B staging):**
     - Loads only `ca-rtk`, `fc_8277c`, `fc_mgr`, `rtl8221b`, `extGphy`, and `rtk_wifi6` (with `rtw_phy_file_path=/etc/conf/ wlan0_efem_type=238 wlan1_efem_type=238` + `iwpriv flash_set para_path=/etc/conf/`), restores `net.ipv6.conf.default.disable_ipv6=0` once `ca-rtk` probing finishes, powers up the external 2.5GbE PHY (`/proc/rtl8221b/rtl8221b`), remaps Switch Ports `4,1,2,3 -> eth0.2..eth0.5` via `/proc/eth_nic/dev_port_mapping`, sets `LED_EPHY0..3` triggers, unused-unit power-down, and 4-core RPS (`/etc/scripts/rps.sh on`), and runs stock `fw_loaded.sh` (which uses only `nv`, zero `configd`) without starting `configd`, `boa`, `systemd`, or `startup`.
3. **`S95fx3060-housekeep` (procd):**
   - In `vendor.mode=full`, periodically runs `/usr/libexec/rtk/lan-mgmt` to keep TCP 22 (SSH) and TCP 80 (LuCI) accepted on `br0` and keep stock `boa` (8080/443) firewalled to `lo` (unless `fx3060.vendor.boa=lan`), keeps `/tmp/resolv.conf` linked to `/rtk/var/resolv.conf`, and preserves OpenWrt's UCI hostname.
4. **Safe Shutdown, Factory Reset & Sysupgrade:**
   - `vendor-shutdown` releases PPPoE (`spppctl force_down`) and DHCP (`SIGUSR2` to `udhcpc`), then commits stock MIB (`mib commit cs now`) only when `/rtk/var/run/configd.pid` is alive (preventing SysV IPC hangs in `drivers_only` mode or post-`kill_remaining` `stage2`), without ever calling `sysconf reboot`.
   - `/sbin/firstboot` optionally resets stock CS MIB (`--include-stock`, guarded by live `configd.pid`) and execs OpenWrt 25.12's `/sbin/factoryreset`.
   - `lib/upgrade/platform.sh` verifies `fwtool` metadata + live PHY IDs + FDT/FIT/SquashFS magics (`hexdump`, matching BusyBox 1.22 in `fwu.sh`), returns exit `74` (`notify_firmware_broken` -> non-forceable) on malformed/oversize images while keeping policy guards (stock-bank protection and PHY ID mismatch) forceable via `-F`, validates tar structure/sizes before any UBI write so a bad image never clears `sw_valid` on an untouched bank, streams `tar -xOf | ubiupdatevol -s <size> -` directly into the inactive bank without staging 28 MiB in `/tmp`, writes `.fx3060_wipe`/`.fx3060_keep.tgz` directly to mounted UBIFS `/overlay` (avoiding Linux 5.10 UBIFS double-mount `EBUSY`), and invokes `vendor-shutdown` before `do_stage2` reboots.

## 5. Building & Offline Verification

On the Linux build host (`mint`, using dedicated ext4 loop volume `/mnt/dpn-fx3060v`):

```bash
cd /mnt/dpn-fx3060v/openwrt-b1
DL_DIR=/mnt/dpn-fx3060v/dl \
BUILD_DIR=/mnt/dpn-fx3060v/build \
BIN_DIR=/mnt/dpn-fx3060v/bin \
STOCK_DUMP_DIR=/path/to/stock-dump \
./build.sh all test
```

Outputs in `$BIN_DIR`:
- `OpenWrt-FX3060V-r*-25.12.6-dlink_dpn-fx3060v-b1-factory.bin` (plain GNU tar + `md5.txt` for D-Link stock Web UI / CLI `fwu_starter.sh`)
- `OpenWrt-FX3060V-r*-25.12.6-dlink_dpn-fx3060v-b1-sysupgrade.bin` (OpenWrt NAND sysupgrade tar + `fwtool` metadata)
- `sha256sums`

## 6. Safe Flashing Procedure (ONLY Once UART Is Reconnected!)

> **Prerequisite:** Reconnect the 115200 8N1 UART console and start capturing the full boot log BEFORE flashing.

1. Confirm the router is booted on **Bank 0** (`cat /proc/cmdline` shows `root=31:8`) running stock `DPN-FX3060V_V2.0.2`.
2. Flash `*-factory.bin` to **Bank 1** via either:
   - Stock Web UI (*Management -> Upgrade Firmware*), which invokes `fwu_starter.sh 1 <img.tar>`, OR
   - Stock root shell: `sh /etc/scripts/fwu_starter.sh 1 /tmp/<factory.bin>` followed by `nv setenv sw_updater openwrt && nv setenv sw_tryactive 1 && reboot`.
3. U-Boot arms the 60-second hardware watchdog (`en_wdt=watchdog 60`) and trial-boots Bank 1 (`root=31:11`).
   - If Bank 1 hangs before `rc35/fw_loaded.sh`, power-cycle or let the watchdog reset: U-Boot automatically falls back to untouched **Stock Bank 0**.
   - Once booted cleanly into OpenWrt on Bank 1, run `fx3060-boot status`, `fx3060-boot hw`, verify 2.5GbE LAN1 (`eth0.2`) + 1GbE LAN2-4 + Wi-Fi 6 + LuCI (`http://<lan-ip>`), and run `/usr/sbin/pathb-capture` to collect the Path B live recon bundle!
