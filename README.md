# OpenWrt 25.12.6 for D-Link DPN-FX3060V (Hardware Revision B1)

Clean-room builder and native **OpenWrt `25.12.6`** ("Path B") port for the **D-Link DPN-FX3060V Hardware Revision B1** (2.5GbE `RTL8221B` variant, stock firmware `DPN-FX3060V_V2.x`).

> **Hardware Revision Warning:** This port targets **Hardware Revision B1 ONLY** (`V2.x` stock firmware, external `RTL8221B` 2.5GbE WAN PHY). If you have **Hardware Revision A1** (`V1.x`, 4× 1GbE), please see [NijikaWrt (`PururinCollective/dpn-fx3060v-a1-openwrt`)](https://github.com/PururinCollective/dpn-fx3060v-a1-openwrt) instead. Both the factory installer (`fwu.sh`) and `sysupgrade` (`platform.sh`) enforce live PHY ID fingerprinting and refuse to flash mismatched hardware.

---

## Screenshots

![LuCI FX3060 Hardware — Overview & Thermals](docs/images/DPN-FX3060V-B1-LuCI-HW.png)

<details>
<summary>LuCI Status → Overview (OpenWrt 25.12.6 on 5.10.70)</summary>

![LuCI Status — Overview](docs/images/DPN-FX3060V-B1-LuCI-Overview.png)

</details>

---

## Architecture & Clean-Room Approach

Because Realtek/Cortina Taurus (`RTL9607DQ` / `RTL8277C`) Linux kernel and FleetConntrack / `rtk_wifi6` driver sources are not publicly available, this project uses a **native OpenWrt userland + minimal stock kernel/driver** architecture ("Path B"):

- **Zero proprietary binaries in this Git repository:** This repository contains only clean-room GPL-2.0 build scripts, OpenWrt overlays, `luci-app-fx3060`, and verification tests. At build time, `openwrt-b1/scripts/extract-stock.sh` extracts the required vendor kernel artifacts from **your own** stock D-Link `V2.0.2` firmware image (`STOCK_FW=...`) or NAND backup (`STOCK_DUMP_DIR=...`).
- **Zero `/rtk` vendor chroot:** Unlike vendor-chroot hybrid ports (such as NijikaWrt on A1), **no** stock `configd`, `boa`, `wscd`, `inetd`, or vendor cloud daemons exist in the rootfs. **100% of userland is native OpenWrt `25.12.6`** (`procd`, `netifd`, `ubus`, `uci`, `wpad-mbedtls`, `dnsmasq`, `odhcpd`, `fw3` + `iptables-zz-legacy`, and full `LuCI`).
- **Minimal stock kernel layer extracted at build time:**
  - Stock Linux `5.10.70` `aarch64` FIT kernel & DTB (optionally repacked via `patch-kimage-oc.py` to unlock `1250–1300 MHz` runtime-only OC steps while keeping boot default at `1000 MHz`)
  - 10 out-of-tree `.ko` modules (`ca-plat-kernel`, `libscfg`, `ca-ne`, `ca-rtk`, `fc_8277c`, `fc_mgr`, `rtl8221b`, `extGphy`, `cfg80211`, `rtk_wifi6` with surgical 5 GHz beacon TIM IE + WPA3-SAE PMKID AssocRsp fixes)
  - Stock PHL RF/SerDes tables (`/etc/conf`, `/etc/serdes`) and matched signed `regulatory.db` + `regulatory.db.p7s`
  - 5 tiny standalone glibc CLI helpers (`nv`, `diag`, `iwpriv`, `ubiupdatevol`, `ubimkvol`) isolated in `/usr/libexec/fx3060/`
- **Compact footprint:** Final SquashFS rootfs is **~9.2 MiB** (XZ, 256 KiB blocks), leaving **~17.1 MiB free** inside B1's `25.07 MiB` `ubi_r1` volume — zero UBI repartitioning required, keeping Stock `V2.0.2` untouched on **Bank 0**.

---

## Hardware Specifications (B1)

| Component | Details |
|---|---|
| **SoC** | Realtek `RTL9607DQ` / `RTL8277C` ("Taurus"), Quad-Core ARM Cortex-A55 (`aarch64`) |
| **RAM / Flash** | 512 MiB DDR / 256 MiB SPI-NAND (dual-bank UBI: Bank 0 + Bank 1 + 32 MiB `rootfs_data` overlay at vol ID 120) |
| **WAN Port (`lan1`)** | 1× 2.5GbE RJ45 (`RTL8221B` external PHY, Switch Port 4, MDIO `0x07`) |
| **LAN Ports (`lan2`–`lan4`)** | 3× 1GbE RJ45 (internal Taurus GbE PHYs, Switch Ports 1–3) |
| **5 GHz Wi-Fi (`wlan0`)** | Realtek `RTL8852CE` 2×2:2 Wi-Fi 6 (AX2400, 160 MHz DFS `HE160`) |
| **2.4 GHz Wi-Fi (`wlan1`)** | Realtek `RTL8192XBE` 2×2:2 Wi-Fi 6 (AX600, `HE20`/`HE40`) |
| **Buttons / LEDs** | GPIO evdev Reset, WPS, Wi-Fi buttons; front-panel netdev/activity LEDs |
| **UART** | `115200 8N1` (`ttyS0`), unlocked U-Boot (`TAURUS#`), `ROTPK undeployed` |

---

## What Works

- **Routing & Hardware Offload:** Realtek FleetConntrack Hardware NAT (`hwnat=1`) + 4-core RPS & IRQ affinity split across all 4 Cortex-A55 cores — verified **1.3–1.4 Gbps TCP over Wi-Fi 6** (exact throughput parity with stock firmware) for both IPv4 and IPv6.
- **Wi-Fi 6 (`wpad-mbedtls`):** Native `hostapd` with WPA2/WPA3-SAE, 160 MHz DFS (`HE160`), `802.11k` / `802.11v`, per-unit factory RF calibration & MACs decoded natively from `/config/config_hs.xml` (`factory-config.uc`), and multi-SSID / guest bridge isolation.
- **IPv4 + IPv6:** Native `fw3` + `iptables-zz-legacy` / `ip6tables-zz-legacy` (with `REJECT -> DROP` wrapper for stock 5.10.70's missing `CONFIG_IP6_NF_TARGET_REJECT`) and `odhcpd` hybrid/relay LAN IPv6.
- **Custom LuCI App (`luci-app-fx3060`):** Found under **System → FX3060 Hardware** with 4 tabs:
  - **Overview & Thermals:** Live CPU frequency, SoC CPU + 5 GHz + 2.4 GHz temperatures, 2.5GbE PHY link speed, FleetConntrack HW/SW flow stats, SER L2 self-heal counter, dual-bank status, **Flush Hardware Flows**, **Reboot to Stock (Bank 0)**, and an inline SVG **Temperature History Since Startup** chart (RAM-only ring buffer via `fx3060-tempmon`).
  - **Hardware & Offload:** Toggle `hwnat`, 4-core `rps`, SoC `power_save`, `auto` WAN/LAN port sync (`wan_port_mask` / `lan_ports`), `console` logs, **Boot CPU Frequency (Stock Safe ≤ 1200 MHz)**, and **Runtime CPU Frequency & Experimental Overclock** (`1250 MHz` verified 4-core SHA-256 stable at 1.0 V; strictly runtime-only, never saved on boot).
  - **Wi-Fi 6 (5 GHz & 2.4 GHz):** Exposes 12 live-verified `rtk_wifi6` driver MIBs (`ofdma_enable`, `txbf`, `txbf_auto_snd`, `txbf_mu` MU-MIMO, `twt_enable`, `ldpc`, `stbc`, `ampdu`, `amsdu`, `powerpercent`, `tx_mode`, `antdiv`) persisted in `/etc/config/fx3060`, plus automatic `fx3060-ser` recovery on Realtek SER L2 resets.
- **Dual-Bank & Power-Safe Same-Bank `sysupgrade`:**
  - Initial flash installs OpenWrt onto **Bank 1**, leaving Stock `V2.0.2` untouched on **Bank 0**.
  - Subsequent upgrades via **LuCI → System → Backup / Flash Firmware** (or `sysupgrade`) automatically detect Stock on Bank 0 and upgrade **Bank 1 in-place from RAM (`stage2`)** with full config retention — arming Bank 0 as the committed fallback *before* writing a single byte so even a power cut mid-flash recovers automatically into Stock Bank 0.
- **Physical Buttons & LEDs:** Zero-CPU `evdev` button daemon (`fx3060-buttons`) dispatching Reset/WPS/Wi-Fi presses to `/etc/rc.button/*`, plus front-panel LED triggers and LuCI Port Status speed/zone-bar integration.

---

## Known Limitations

- **Stock 5.10.70 Kernel Lock-In:** Kernel features not compiled into stock `5.10.70` (`nftables`/`firewall4`, WireGuard, CAKE SQM, `CONFIG_BRIDGE_VLAN_FILTERING`, `CONFIG_IP6_NF_TARGET_REJECT`) are unavailable.
- **Do Not Install `kmod-*` Packages:** Pure userland packages install normally via `apk` / LuCI Package Manager, but installing `kmod-*` packages from upstream OpenWrt `25.12.6` repos will fail or pull incompatible `6.x` kernel modules.
- **GPON / PON:** Not included in the base router image (Ethernet 2.5GbE WAN + 3× 1GbE LAN + Wi-Fi 6 only).
- **Wi-Fi 6 Beacon Protection (`beacon_prot`):** Defaulted to `0` because stock `rtk_wifi6.ko` does not sign BIP beacons; WPA2-PSK, WPA3-SAE (including cached-PMKID reconnects via surgical `check_assoc_rsp_by_hostapd()` patch), and 802.11w PMF all work natively.

---

## Building from Source (Linux x86_64)

Prerequisites: standard Linux build tools (`bash`, `python3`, `tar`, `zstd`, `xz`, `mksquashfs`, `unsquashfs`, `curl`/`wget`, `dtc`, `u-boot-tools`, and optionally `lzma-alone` for 1250–1300 MHz runtime OC OPPs and `qemu-aarch64` + `shellcheck` for the full 103-check test suite).

Supply **either** a stock D-Link B1 firmware `.bin` (`STOCK_FW`) **or** your NAND dump directory (`STOCK_DUMP_DIR`):

```bash
cd openwrt-b1
STOCK_FW=/path/to/DPN-FX3060V_V2.0.2.bin ./build.sh
STOCK_FW=/path/to/DPN-FX3060V_V2.0.2.bin ./build.sh test
```

Build outputs are placed in `openwrt-b1/bin/` (override with `DL_DIR`, `BUILD_DIR`, `BIN_DIR`):
- `*-factory.bin` — Upload via Stock D-Link Web UI (`http://192.168.1.1/`) to install OpenWrt onto **Bank 1** while keeping Stock on **Bank 0**.
- `*-sysupgrade.bin` — Upload via OpenWrt LuCI (**System → Backup / Flash Firmware**) or `sysupgrade` for direct in-place upgrades on Bank 1 (preserving Stock Bank 0 and OpenWrt config).
- `sha256sums` — Checksums for both images.

---

## Dual-Bank CLI (`fx3060-boot`)

```sh
fx3060-boot status     # Show running bank, U-Boot vars, and Bank 0 / Bank 1 versions
fx3060-boot hw         # Verify B1 PHY fingerprint
fx3060-boot switch 0   # Switch back to Stock Bank 0 (reboot to apply)
```

---

## Repository Layout

- [`openwrt-b1/`](openwrt-b1/) — Clean-room OpenWrt `25.12.6` builder, device profile, rootfs overlay (`files/`), `luci-app-fx3060`, and 103-check offline + `qemu-aarch64` test suite (`tests/run.sh`).
- [`docs/`](docs/) — Architecture and porting notes.
- [`scripts/`](scripts/) — Hardware probing, DTB inspection, and shared UART multiplexer helpers.
- [`PROJECT_NOTES.md`](PROJECT_NOTES.md) — Detailed reverse-engineering and bring-up log.

## Credits & Related Projects

- **[NijikaWrt (`PururinCollective/dpn-fx3060v-a1-openwrt`)](https://github.com/PururinCollective/dpn-fx3060v-a1-openwrt)** — Pioneering OpenWrt port for the D-Link DPN-FX3060V **Hardware Revision A1**, whose early documentation, `fwu.sh` / dual-bank UBI research, and hardware notes helped kick off this B1 port.
- **[OpenWrt](https://openwrt.org/)** — Upstream `25.12.6` `armsr/armv8` userland, `LuCI`, `ucode`, and ImageBuilder.

## License

All original scripts, overlays, and `luci-app-fx3060` files in this repository are licensed under **GPL-2.0-only** (`SPDX-License-Identifier: GPL-2.0-only`).
