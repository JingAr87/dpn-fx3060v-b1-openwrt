# D-Link DPN-FX3060V (Hardware Revision B1 — 2.5G Variant) — RE & OpenWrt Porting Log

> **Safety Rule:** **DO NOT flash or modify non-volatile memory** until Stage 1B (UART console & recovery test) and Stage 2 (architecture & porting plan) are complete and explicitly approved.

---

## 1. Executive Summary — Stage 1 (Recon/Backup/UART) & Stage 2 Gate: **100% GO!**

Both **Stage 1A (Network Shell & Full Backup)**, **Stage 1B (Bidirectional UART & Uncut Cold-Boot Log)**, and the **Stage 2 Go/No-Go Hardware Feasibility Gate** are **COMPLETE** with zero blockers:
- **Hardware OTP Secure Boot (`BL1`/`BL2`):** **UNDEPLOYED!** Confirmed live from `BL1` and `BL2` cold-boot output:
  - `BL1`: `NOTICE: ROTPK undeployed`
  - `BL2`: `NOTICE: ROTPK undeployed` + `NOTICE: AES Key undeployed`
- **U-Boot (`BL33`):** **Unlocked (`TAURUS# `)**, `Hit any key to stop autoboot: 1`, auto-scans active LAN port (`active_port=3` @ 1000M Full), **no** `CONFIG_FIT_SIGNATURE` enforcement, and dual-bank A/B UBI boot (`b1` / `b2`) with TFTP helpers.
- **Firmware Upgrade (`boa` / `fwu_starter.sh` / `fwu.sh`):** **Unsigned plain GNU `.tar` + `md5.txt`** executing `sh fwu.sh <bank> <img.tar>` as `root`.
- **Bidirectional UART (`115200 8N1`):** Verified both RX and TX via shared live mux (`uart-mux`, uncut 5,864-line cold-boot log archived locally under `logs/stock_coldboot_full.log`).

### Key Revelations
1. **Exact Hardware Revision:** **D-Link DPN-FX3060V Hardware Revision `B1`** running stock firmware **`DPN-FX3060V_V2.0.2`** (`Sun Jan 14 18:44:00 CST 2024`).
   - Upstream `PururinCollective/dpn-fx3060v-a1-openwrt` (NijikaWrt) currently supports **`A1` only** (4x 1GbE, `V1.x`) and explicitly lists **`B1`** (2.5GbE `RTL8221B`, `V2.x`) as the next unsupported target (`docs/PORTING.md`).
2. **Critical Differences vs. `A1` Discovered Already:**
   - **Kernel:** Linux **`5.10.70`** `aarch64` SMP (`Realtek ASDK64-10.2.0 Build 3544`), `CONFIG_ARCH_REALTEK_TAURUS=y`, `CONFIG_RTL8277C_SERIES=y`, `CONFIG_FC_RTL8277C_SERIES=y`.
   - **2.5GbE Switch / PHY Topology (`scfg.txt` + `diag rt_port`):**
     - Switch Ports `0..3`: Internal 1GbE PHYs at MDIO `0x01..0x04` (`PHY ID = 0x001CCAC4`)
     - Switch Port `4`: External **Realtek `RTL8221B` 2.5GbE PHY** at MDIO `0x07`, interface mode `0x0a` (HiSGMII / 2.5G SerDes), **`PHY ID = 0x001CC849`** (`rtl8221b.ko` + `extGphy.ko`)
     - Switch Port `5`: Disabled (`ENABLE=0`, MDIO base `0x00` aliases broadcast `0x001CC849` when queried via `diag`!) — **Pitfall caught:** `diag rt_port get phy-reg port 5` returns `0x001CC849` because `CFG_ID_PHY_BASE_ADDR[5] = 0x00` (MDIO broadcast)! Thus live `DEVICE_PHY_IDS` across ports `0..6` reads:
       `001ccac4 001ccac4 001ccac4 001ccac4 001cc849 001cc849 ffffffff`
     - Switch Port `6`: Internal GPON / XGE PON MAC (`0xFFFF 0xFFFF`, `CFG_ID_PHY_INTERFACE = 0x08`)
     - **Exact Physical Port Remapping (`etc/config_default_hs.xml` -> `PORT_REMAPPING="04,01,02,03"`):**
       - **LAN1 (2.5GbE RJ45)** -> **Switch Port `4`** (`eth0.2` / `nas0`, external `RTL8221B` 2.5G PHY `0x001CC849`)
       - **LAN2 (1GbE RJ45)** -> **Switch Port `1`** (`eth0.3`, internal GbE PHY `0x001CCAC4`)
       - **LAN3 (1GbE RJ45)** -> **Switch Port `2`** (`eth0.4`, internal GbE PHY `0x001CCAC4`)
       - **LAN4 (1GbE RJ45)** -> **Switch Port `3`** (`eth0.5`, internal GbE PHY `0x001CCAC4`, currently connected to `mint` at `1000M Full`)
       - *(Switch Port `0` is unpopulated on B1 since LAN1 moved to external 2.5G Port `4`! Also eFEM type: `HW_WLAN0_FEM_TYPE=238`, `HW_WLAN1_FEM_TYPE=238`, Country `MY`, RegDomain `3`.)*
   - **UBI Rootfs Volume Size Difference (`B1` vs `A1`):**
     - On `A1`, `ubi_r0` / `ubi_r1` are **70 MiB** (`0x4600000`), leaving only ~32 MiB free on `ubi0`.
     - On **our `B1` (`V2.0.2`)**, `ubi_r0` / `ubi_r1` are **25.1 MiB** (`207 LEBs = 26,284,032 bytes`), even though U-Boot env still lists `pfl_rootfs1_sz=0x4600000`! Meanwhile, `ubi0` has **95.4 MiB (`788 LEBs`) of unallocated free space** (and **0 bad blocks**, max erase count = `2`).
3. **Static Secure Boot, U-Boot & Firmware Upgrade Gate Audit (COMPLETED — GREEN LIGHT FOR STAGE 2!):**
   - **`mtd0_boot.bin` FIP & TBBR Layout (`0x40000` & `0x100000`):**
     - `0x00000..0x40000` (256 KiB): `BL1`/`BL2` bootstrap (`Built: 14:51:16, Nov 30 2022`), includes built-in `BL2 Xmodem` recovery menu and `ROTPK undeployed` check.
     - `0x40000` (`FIP0`) and `0x100000` (`FIP1`) are **byte-for-byte identical** ARM Trusted Firmware FIP containers (`644,327 B` each, `magic=0xaa640001`), each holding 9 entries:
       - `[0]` `TRUSTED_BOOT_FW_BL2` (`141,032 B`)
       - `[1]` `EL3_RUNTIME_FW_BL31` (`32,792 B`)
       - `[2]` `NON_TRUSTED_FW_BL33` (`462,868 B` — raw AArch64 `U-Boot 2020.01-00006-g383a9b08a5 (Jan 14 2024 - 18:23:09 +0800)Taurus-SoC`)
       - `[3]..[8]` **Confirmed TBBR X.509 v3 DER Certificates** (`1,001`–`1,558 B`, dated `2024-01-14 10:23:16Z` → `2044-01-09`): `Trusted Key`, `SoC FW Key`, `Non-Trusted FW Key`, `Trusted Boot FW`, `SoC FW Content`, and `Non-Trusted FW Content` certs. *(Whether OTP `ROTPK` is burned on this unit will be confirmed via UART cold boot + U-Boot `otp read rotpk`, though we **never** need to modify `mtd0`!)*
   - **BL33 (`U-Boot 2020.01`) Console & `CONFIG_FIT_SIGNATURE` Audit:**
     - **U-Boot Console:** **Unlocked** — standard `Hit any key to stop autoboot: %2d ` (`bootdelay=1`) dropping to `TAURUS# `. **No** `AUTOBOOT_KEYED`, `bootstopkey`, or console password. Includes `otp read rotpk` / `otp read chip_mode` and TFTP helpers.
     - **FIT Signature Enforcement:** **Disabled / Not compiled in!** Although U-Boot's appended control DTB (`+0x70760`, `2,228 B`) has an unpopulated SDK template stub (`signature { key-dev { required = "conf"; algo = "sha1,rsa2048"; key-name-hint = "rtk_key"; }; }`), there are **zero** `rsa,modulus` / `rsa,num-bits` public-key properties in the DTB and no `rsa_verify` code strings in `BL33`. Live `ubi0_2_k0.bin` has no signature node and boots directly; non-FIT images even fall back to `booti`.
   - **Stock Web UI / `fwu` Upgrade Check (`ubi0_3_r0.bin`):**
     - **Plain GNU `.tar` + `md5.txt` ONLY — NO cryptographic signature or encryption!**
     - `fwu_starter.sh` extracts `fwu.sh` (or `fwu.sh.gz`) + `md5.txt` from the uploaded `.tar`, verifies `md5sum fwu.sh` against `md5.txt`, and executes the tarball's own `sh fwu.sh <bank> <img.tar>` as `root`.
     - Stock `fwu.sh` checks `hw_ver` (`RTL960x` or `"skip"`), `md5.txt` for `dtb`/`kimage`/`rootfs`, `fwu_ver != /etc/version`, and volume byte sizes (`rootfs <= ubi_r<n>` = `26,284,032 B` on B1). *(The `"Invalid signature!"` string in `boa` is only for XML config backup/restore header tags.)*

---

## 2. Measured Hardware Inventory (DPN-FX3060V B1)

| Component | Measured Value | Source |
|---|---|---|
| **SoC** | Realtek `RTL9607DQ` / `RTL8277C` ("Taurus" `TAURUS_TAPEOUT_2_0`, 15×15 BGA), 4× Cortex-A55 @ 1000 MHz | UART `BL1`/`BL2`, `/proc/cpuinfo`, `kernel_config.gz` |
| **DT Model / Compat** | `Realtek Taurus ENG Board` / `realtek,taurus` | `/proc/device-tree/model` |
| **RAM** | 512 MiB (4 Gb) **DDR3-1866** (`933 MHz`, 16-bit mode, `MemTotal: 459132 kB`) | UART `BL2`/U-Boot, `stock_live.dts` |
| **SPI-NAND** | **Winbond `W25N02KVZEIE`** (`0xEFAA22`), 256 MiB, 2 KiB page, 128 B OOB (on-die ECC), 128 KiB block @ 100 MHz | UART `BL1`/`BL2`/U-Boot, `ubinfo -a` |
| **2.5GbE PHY** | Realtek `RTL8221B` (`0x001CC849`) on Switch Port 4 (MDIO `0x07`, SerDes `0x0a`, LEDs `LED_8221B_P4_0..2`) | UART, `scfg.txt`, `lsmod`, `diag rt_port` |
| **1GbE Switch PHYs** | 4× Internal GbE PHYs (`0x001CCAC4`) on Switch Ports 0–3 (Ports 1–3 = LAN2–LAN4; Port 0 unpopulated) | `config_default_hs.xml`, `scfg.txt` |
| **Wi-Fi 5 GHz (PCIe0)** | `0000:01:00.0` — `0x10ec:0xc852` (`RTL8852CE` `RFE54` + **`RTK66587_BPF`** eFEM, `rtk_wifi6.ko`) | UART PHL init, `/sys/bus/pci/devices/*` |
| **Wi-Fi 2.4 GHz (PCIe1)** | `0001:01:00.0` — `0x10ec:0x0192` (`RTL8192XBE` `RFE54` + **`RTK66287`** eFEM, `rtk_wifi6.ko`) | UART PHL init, `/sys/bus/pci/devices/*` |
| **PCIe2** | `pcie@f4327000` — `status = "disabled"` | `stock_live.dts` |
| **VoIP / FXS SLIC** | **Intel / MaxLinear Lantiq `DXS101`** (`slic(0) dxs101`, 1× FXS on `spi@f43290d8`, `CA8277_04` GPIO profile) | UART SLIC init, `stock_live.dts` |
| **Buttons (`gpio-keys`)** | `btn,reset` (`<0x2a 0x3 0x1>`), `btn,wps` (`<0x2a 0x7 0x1>`), `btn,wifi` (`<0x28 0x8 0x1>`) | `stock_live.dts` |
| **LEDs (`rtk_gpio_led`)** | `LED_PPP_G`, `LED_LOS`, `LED_FXS`, `LED_PON`, `LED_PWR_G`, `LED_FXS_NET`, `LED_EPHY0..3`, `LED_FXS1`, `LED_WPS_G` | `stock_live.dts` |
| **Hardware Watchdog** | `/dev/watchdog0` (`cortina,wdt` @ `0xf432901c`), driven by `/bin/rtk_watchdog -p 6` | `stock_live.dts`, `rc34` |

---

## 3. Flash, MTD & Dual-Bank UBI Layout (`B1` `V2.0.2`)

### Raw SPI-NAND (`ca_spinand_flash`)
| MTD | Name | Offset | Size | Notes |
|---|---|---|---|---|
| `mtd0` | `boot` | `0x0000000` | `0x0200000` (2 MiB) | ATF BL1/BL2 + FIP0 (`0x40000`) + FIP1 (`0x100000`, BL31 + U-Boot) |
| *(gap)* | *(unmapped)* | `0x0200000` | `0x0080000` (512 KiB) | Reserved between `boot` and `env` |
| `mtd1` | `env` | `0x0280000` | `0x0040000` (256 KiB) | U-Boot environment copy 1 |
| `mtd2` | `env2` | `0x02C0000` | `0x0040000` (256 KiB) | U-Boot environment copy 2 (`Valid environment: 2`) |
| `mtd3` | `static_conf` | `0x0300000` | `0x0040000` (256 KiB) | Static board config |
| `mtd4` | `ubi_device` | `0x0340000` | `0xF5C0000` (245.75 MiB) | `ubi0` (1966 PEBs, LEB = 126,976 B / 124 KiB) |
| *(tail)* | *(unmapped)* | `0xF900000` | `0x0700000` (7 MiB) | End-of-flash / BBT area |

### `ubi0` Volumes (Active Boot: Bank 0 — `sw_active=0`, `sw_commit=0`, `sw_tryactive=2`, `root=31:8`)
| Vol ID | Gluebi MTD | Name | LEBs | Size | Purpose |
|---|---|---|---|---|---|
| `0` | `mtd5` | `ubi_Config` | 83 | 10.1 MiB | UBIFS mounted at `/var/config` (`config.xml`, `scfg.txt`, `rtkbosa_k.bin`) |
| `1` | `mtd6` | `ubi_DTB0` | 3 | 372 KiB | Bank 0 FDT (`28,457 B` actual DTB) |
| `2` | `mtd7` | `ubi_k0` | 50 | 6.1 MiB | Bank 0 Kernel FIT (`3,776,095 B`, LZMA `Image` + `fdt-1`, unsigned) |
| `3` | `mtd8` | `ubi_r0` | 207 | **25.1 MiB** | Bank 0 SquashFS rootfs (`root=31:8`) — **currently booted** |
| `4` | `mtd9` | `ubi_DTB1` | 3 | 372 KiB | Bank 1 FDT (identical MD5 to `ubi_DTB0`) |
| `5` | `mtd10` | `ubi_k1` | 50 | 6.1 MiB | Bank 1 Kernel FIT (`DPN-FX3060V_V2.0.2`) |
| `6` | `mtd11` | `ubi_r1` | 207 | **25.1 MiB** | Bank 1 SquashFS rootfs (`root=31:11`) |
| `7` | `mtd12` | `ubi_framework1` | 67 | 8.1 MiB | Vendor framework slot 1 |
| `8` | `mtd13` | `ubi_framework2` | 67 | 8.1 MiB | Vendor framework slot 2 |
| `9` | `mtd14` | `ubi_apps` | 397 | 48.1 MiB | Vendor apps / OSGi / cloud bundle |
| *(free)* | — | — | **788** | **95.4 MiB** | Unallocated LEBs available on `ubi0` |

---

## 4. Verified Backups Location & Checksums

- **Primary Full Backup (Linux build host):** `<STOCK_DUMP_DIR>/backups/` (includes 246 MiB `mtd4_ubi_device.bin`, `mtd0`..`mtd3`, `mtd0` w/ OOB, `ubi0_0`, `ubi0_2`, `ubi0_3`, `var_config_and_etc.tar.gz`, and `CHECKSUMS.txt`)
- **Local Mirror (`.gitignore`d):** `backups/` (`mtd0`..`mtd3`, `stock_live.dtb`, `kernel_config.gz`, `CHECKSUMS.txt`) and `extracted/` (`stock_live.dts`, `ubi0_1_DTB0.dts`, `nv_getenv.txt`, `b1_phy_probe.txt`)
- All raw dumps/vendor files are excluded from Git via `.gitignore` (clean-room safe).

---

## 5. Next Steps: Stage 1B (UART) & Stage 2 (Architecture & Porting Strategy)

### Stage 1B — Physical UART Pinout & Cold Boot Capture — **[COMPLETED]**
- [x] Connected CH340 (`115200 8N1`) via shared `uart-mux` on `mint`; verified bidirectional RX + TX (`Password:` prompt echoed cleanly).
- [x] Captured complete uncut 5,864-line (`262 KB`) stock cold-boot log (`BL1` -> `BL2` -> `BL31` -> `U-Boot` -> `Linux 5.10.70`) archived in local `logs/stock_coldboot_full.log`.
- [x] Confirmed `ROTPK undeployed` + `AES Key undeployed` in `BL1`/`BL2` and `Hit any key to stop autoboot: 1` + auto-port-scan Ethernet in U-Boot.

### Stage 2 — Path A Build (OpenWrt 25.12.6 Hybrid) & Path B Bridge — **[BUILT & VERIFIED OFFLINE]**
- [x] **Isolated Linux Build Environment:** Dedicated 16 GiB sparse ext4 virtual disk mounted at `/mnt/dpn-fx3060v` (keeps POSIX permissions/symlinks/fakeroot clean off NTFS).
- [x] **Clean-Room B1 OpenWrt 25.12.6 Builder (`openwrt-b1/`):**
  - Builds directly from our verified B1 flash dump (`ubi0_1_DTB0.bin`, `ubi0_2_k0.bin`, `ubi0_3_r0.bin`) or any stock D-Link B1 `.bin` firmware tar, plus SHA256-verified official OpenWrt `25.12.6` `armsr/armv8` ImageBuilder (`uhttpd`, `rpcd`, `luci-base`, `luci-mod-status`, `luci-mod-system`, `luci-theme-bootstrap`, `luci-app-package-manager`, `ucode-mod-socket`, `iw-full`, `ethtool`).
  - Solves B1's **25.1 MiB (`26,284,032 B`) `ubi_r1`** limit cleanly using **SquashFS XZ 256 KiB blocks (`-b 262144`)** — final `rootfs.squashfs` is **`23,597,056 B` (22.50 MiB)** with **2.56 MiB (`2,686,976 B`) spare headroom**, requiring **zero UBI volume resizing** and keeping **Bank 0 Stock `V2.0.2` 100% untouched**!
  - Preinit & system hooks: clean `/etc/inittab` (`ttyS0`), `01_fx3060_sysinfo` (`dlink,dpn-fx3060v-b1`), `03_fx3060_bootenv` (creates `/var/run` for `rtknv.lock` and reconciles Taurus U-Boot's non-persisting `saveenv` on trial boots), `75_fx3060_rootfs_data` (creates UBIFS `rootfs_data` at explicit UBI vol ID `120` so `root=31:8`/`31:11` gluebi MTD numbers never shift, capped at 32 MiB so ~60 MiB stays free on `ubi0` for Path B), `/sbin/firstboot` wrapping OpenWrt 25.12's `/sbin/factoryreset`.
  - Hardened dual-bank installers: `firmware/fwu.sh` (verified against stock BusyBox 1.22 `hexdump`, zero `od` dependency) and `files/lib/upgrade/platform.sh` (verifies `fwtool` metadata + live PHY IDs + FDT/FIT/SquashFS magics, returns `74` non-forceable broken on malformed/oversize images, validates tar/sizes pre-write so a bad image never clears `sw_valid` on an untouched bank, streams `tar -xOf | ubiupdatevol -s <sz> -` without staging 28 MiB in `/tmp`, writes overlay markers directly to mounted UBIFS `/overlay`, and runs `vendor-shutdown` with a live `configd.pid` guard before `mib commit cs now`).
  - Vendor chroot isolation (`/rtk`): `rc0..rc9` synchronous with `net.ipv6.conf.default.disable_ipv6=1` (prevents `ca_ne` MLD panic), `rc10..rc63` background, `boa` moved to port `8080` (firewalled to `lo` by default), `uhttpd` HTTPS disabled (avoids port 443 collision with `boa`), `inetd` SSH disabled, `rtk_watchdog` disabled (`procd` owns `/dev/watchdog0`), `ccom_linkkit` (Alibaba Cloud IoT) neutered, `/tmp/resolv.conf` linked to `/rtk/var/resolv.conf`, stock `libc.so.6` syslog redirected `/dev/log` -> `/var/slg` relayed to `logd` via `ucode-mod-socket` `logrelay`.
  - **Built Artifacts on `mint` (`/mnt/dpn-fx3060v/bin/`):**
    - `OpenWrt-FX3060V-r*-25.12.6-dlink_dpn-fx3060v-b1-factory.bin` (GNU tar + `md5.txt` for D-Link stock Web UI / `fwu_starter.sh`)
    - `OpenWrt-FX3060V-r*-25.12.6-dlink_dpn-fx3060v-b1-sysupgrade.bin` (OpenWrt NAND sysupgrade tar + `fwtool` metadata)
  - **Offline Verification (`openwrt-b1/tests/run.sh`):** **82/82 passing checks** including strict `shellcheck` on all bash & POSIX/ash scripts, LF & SPDX lint, `03_fx3060_bootenv`, `75_fx3060_rootfs_data`, `fx3060-boot` (`status`/`hw`/`commit`), `lan-mgmt` (`full` & `drivers_only`), `vendor-shutdown` (live vs dead `configd.pid`), `pathb-capture` (`hostapd.conf.wlan{0,1}` globbing + passphrase/PSK/WPS-PIN/scfg redaction), `firstboot` (overlay-only & `--include-stock`), 8-scenario `fwu.sh` dry-run against the real factory image, `platform_check_image` (stock-bank guard, `fwtool` PHY ID guard, and exit `74` non-forceable malformed image check), `platform_pre_upgrade` (streaming happy path, write-failure `sw_valid=0`, and pre-write rejection preserving untouched `sw_valid`), stage rootfs permission/inittab/firstboot audit, live `qemu-aarch64` `ucode` `logrelay` Unix datagram test, `qemu-aarch64` stock BusyBox 1.22 `sh -n` + `hexdump` check, `dumpimage`, `dtc`, and `fwtool`.
- [x] **Path B Bridge & Complete Hardware-Init RE Mapping (`docs/PATH_B_ROADMAP.md`):**
  - Mapped exact zero-`configd` hardware module tree and cold-boot init sequence from `stock_r0` + 5,864-line UART log:
    - `ca-plat-kernel` -> `libscfg` (`/config/scfg.txt`) -> `ca-ne` (default `eth0.7->port 4`; remap via `echo "4 eth0.2" > /proc/eth_nic/dev_port_mapping`) -> `ca-rtk` / `fc_8277c` / `fc_mgr`
    - `rtl8221b` + `extGphy` (DTB-probed C45 PHY addr 7 on Port 4; starts powered down -> `echo power_up > /proc/rtl8221b/rtl8221b`, status via `/proc/rtl8221b/link_status`)
    - `cfg80211` -> `rtk_wifi6` (`vermagic: 5.10.70 SMP mod_unload aarch64`, `CONFIG_MODVERSIONS` disabled, standard `driver=nl80211` `hostapd`) with `rtw_phy_file_path=/etc/conf/ wlan0_efem_type=238 wlan1_efem_type=238` + `iwpriv wlan{0,1} flash_set` factory RF calibration (`xcap`, `thermalA..D`, `tssi`, `rx_gain`, `para_path=/etc/conf/`).
    - Confirmed `/bin/nv` (`libc` only; `fw_loaded.sh` needs zero `configd`), `/bin/iwpriv`, and `/bin/diag` all run standalone without `configd`.
    - Confirmed `board_init.sh` LED triggers (`LED_EPHY0..3`) and unused-unit power-down (`/proc/realtek/8277x_POWER_DOWN_UNUSED_UNIT` + `g3_phy_ctrl_bit_clr`), plus zero-`configd` 4-core RPS (`/etc/scripts/rps.sh on`).
  - Baked **`uci set fx3060.vendor.mode=drivers_only`** staging mode (including RTL8221B `power_up`, `dev_port_mapping`, `rtw_phy_file_path`, restoring `disable_ipv6=0` post-probe, LED triggers, unused-unit power-down, and `rps.sh on`) and **`/usr/sbin/pathb-capture`** live recon bundler (capturing `hostapd.conf.wlan{0,1}` with passphrase/PSK/WPS-PIN redaction, PHY BMCR + IDs, and live-`configd`-guarded `HW_WLAN[01]` RF calibration export) directly into the Path A image!

### Stage 3 — First Hardware Boot (Path A) — **[BOOTED, COMMITTED & CAPTURED!]**
- [x] **First-Try Live Boot on Bank 1 (`root=31:11`):** Uploaded `*-factory.bin` via D-Link Stock Web UI (zero UART required!).
- [x] **Verified Live System State (`ssh root@192.168.19.1` & `http://192.168.19.1/`):**
  - `Linux DPN-FX3060V-B1 5.10.70 aarch64`, OpenWrt `25.12.6`, `model = D-Link DPN-FX3060V (B1)`, `board_name = dlink,dpn-fx3060v-b1`.
  - **Dual-Bank Commit Confirmed (`fx3060-boot status`):** `sw_active=1`, `sw_commit=1`, `sw_tryactive=2`, Bank 0 Stock `DPN-FX3060V_V2.0.2` 100% untouched, live PHY fingerprint matches `001ccac4 ... 001cc849 001cc849 ffffffff`.
  - **First-Boot `mknod` Bug Caught & Fixed:** On Boot #1, `75_fx3060_rootfs_data` created `ubi0_120` (`30 MiB` UBIFS `rootfs_data`) cleanly, but `80_mount_root` failed (`cannot open "/dev/ubi0_120", error -22`) because `ubimkvol` created the node in `devtmpfs` rather than preinit's `tmpfs /dev`. Rebooting once resolved it immediately (`overlayfs:/overlay 27.8M /`, `dropbear` SSH ED25519 + LuCI both live!), and `mknod` was added to `openwrt-b1/files/lib/preinit/75_fx3060_rootfs_data` so future factory installs mount `/overlay` on Boot #1.
- [x] **Live Path B Blueprint Captured (`/usr/sbin/pathb-capture` -> `extracted/pathb-recon-20261130-033115.tar.gz`, 22.8 KB):**
  - Confirmed **both** Wi-Fi 6 radios (`wlan0` `RTL8852CE` 5 GHz `VHT160`/`HE160`, `wlan1` `RTL8192XBE` 2.4 GHz `HT40+`/`HE40`) use **standard `driver=nl80211` `hostapd`**!
  - Captured full sanitized `hostapd.conf.wlan0`/`wlan1`, `iw_list.txt` (15 KB), `mib_hw_rfcal.txt` (24 KB), `proc_rtk_wifi6.txt` (25 KB), `proc_fc.txt`, `proc_rtk_smux.txt`, `diag_phy_ids.txt` (BMCR `0x1140` on ports 0–3, `0x1040` on port 4), `leds.txt`, and `iptables`/`ebtables`.

### Stage 4 — Path B Live Proof (`drivers_only` Over UART) — **[100% CRACKED & PROVEN!]**
- [x] **Zero-Daemon 21-Second Boot:** `fx3060.vendor.mode=drivers_only` booted in ~21s with `260 MiB` free RAM and **zero** `boa`, `configd`, `systemd`, `startup`, `omci_app`, `VoIP`, or `smuxdev.ko` (`uart_logs/drivers_only_boot.log`).
- [x] **All 3 Path B Hardware Unknowns Solved Live:**
  1. **Internal GbE Ports 1–3 & 2.5GbE Port 4 Power-Up:** Confirmed `ca-rtk` probes internal GbE ports 0–3 powered down (`BMCR 0x1940`, bit 11 set), and `rtl8221b.ko` exposes **`/proc/rtl8221b/phy`** (not `/proc/rtl8221b/rtl8221b`!). Running `echo power_up > /proc/rtl8221b/phy` immediately enables `RTL8221B` (`addr 7`), negotiates SGMII/HiSGMII via `extGphy`, pulls WAN DHCP (`192.168.0.145`), and pings `1.1.1.1` (`9.5 ms`) on **`eth0.2`**! Running `diag rt_port set phy-reg port $p page 0 register 0 data 0x1140` for `p in 1 2 3` brings up LAN2–LAN4 at `1Gbps/FULL` with zero `configd`.
  2. **Plain Native `br-lan` (Zero `smuxdev`):** Assigning real MACs to `eth0` and `eth0.2..eth0.5` and enslaving them directly into a native Linux bridge `br-lan` (`192.168.19.1/24`) passed `0.365 ms` ping + full SSH immediately with zero `smuxdev`/`smuxctl`!
  3. **Native OpenWrt `hostapd` on Both AX3000 Wi-Fi 6 Radios:** Assigning factory MACs (`wlan0` / `wlan1` probe as `00:00:00:00:00:00`, which Linux bridge rejects until set!) and launching stock OpenWrt `25.12.6` `/usr/sbin/hostapd` (`driver=nl80211`) immediately reached `AP-ENABLED` on BOTH `wlan0` (`RTL8852CE` 5 GHz, ch 36, 80 MHz, 802.11ax) and `wlan1` (`RTL8192XBE` 2.4 GHz, ch 6, 20 MHz, 802.11ax) and bridged cleanly into `br-lan` (`eth0.2 eth0.3 eth0.4 eth0.5 wlan0 wlan1`)!
- **Next Step (Ready for `/boost`):** Build the **pure native Path B OpenWrt `25.12.6` image** (dropping the `/rtk` chroot daemons completely, keeping only the minimal `5.10.70` `.ko` drivers + `/etc/conf/` PHL tables + standalone `nv`/`diag`/`iwpriv`, adding full LuCI `luci-mod-network` + `dnsmasq` + `firewall` + `wpad`/`hostapd` + factory MAC/RF-calibration boot script from `ubi_Config/config_hs.xml`, and shrinking rootfs to ~12–15 MiB!).

### Stage 5 — Pure Native Path B Image Build (OpenWrt `25.12.6`, Zero `/rtk` Chroot) — **[BUILT & VERIFIED OFFLINE — READY FOR REVIEW BEFORE FLASHING]**
- [x] **Eliminated `/rtk` Vendor Chroot Completely:** Stripped `boa`, `configd`, `systemd`, `startup`, `VoIP`, `omci_app`, `smuxdev.ko`, `logrelay`, and `patch-vendor.sh`. Kept **only** the minimal hardware payload extracted directly into the native OpenWrt rootfs:
  - 10 minimal `5.10.70` `.ko` modules installed **flat** in `/lib/modules/5.10.70/*.ko` (matching OpenWrt `/sbin/kmodloader`'s flat glob): `ca-plat-kernel.ko`, `libscfg.ko`, `ca-ne.ko`, `ca-rtk.ko`, `fc_8277c.ko`, `fc_mgr.ko`, `rtl8221b.ko`, `extGphy.ko`, `cfg80211.ko`, `rtk_wifi6.ko`.
  - `/etc/conf/{rtl8852ce,rtl8192xbe}/` PHL RF tables, `/etc/serdes/`, `/lib/firmware/regulatory.db*`, and fallback `/etc/fx3060/{scfg.txt,default_scfg.txt}`.
  - 5 standalone glibc helpers (`nv`, `diag`, `iwpriv`, `ubiupdatevol`, `ubimkvol`) + their exact 5 `NEEDED` shared libs (`ld-linux-aarch64.so.1`, `libc.so.6`, `libpthread.so.0`, `librtk.so`, `libiw.so.29`) in `/usr/libexec/fx3060/{bin,lib}`, exposed on `PATH` via `/usr/libexec/fx3060/wrap` (zero chroot).
- [x] **Full Native OpenWrt `25.12.6` Networking, Firewall, Wi-Fi 6 & LuCI:**
  - Packages: `netifd`, `dnsmasq`, `odhcpd-ipv6only`, `odhcp6c`, `ppp`, `ppp-mod-pppoe`, `firewall` (`fw3`) + `iptables-zz-legacy` + `ip6tables-zz-legacy` (matching stock `5.10.70` built-in `CONFIG_IP_NF_IPTABLES=y`/`CONFIG_IP6_NF_IPTABLES=y`, excluding `firewall4`/`nftables`), `wpad-basic-mbedtls` + `wifi-scripts` + `iw-full` + `iwinfo` (excluding unsigned OpenWrt `wireless-regdb` so stock `5.10.70` `CONFIG_CFG80211_REQUIRE_SIGNED_REGDB=y` always gets the PKCS#7-matched stock `regulatory.db` + `regulatory.db.p7s` pair), and full LuCI (`luci-base`, `luci-mod-status`, `luci-mod-system`, `luci-mod-network`, `luci-app-firewall`, `luci-app-package-manager`, `rpcd-mod-iwinfo`).
  - **Default Port Layout (`etc/board.d/01_fx3060_b1`):** **2.5GbE `eth0.2` (Switch Port 4, `RTL8221B`) as WAN** (`dhcp`/`dhcpv6`) and **3× 1GbE `eth0.3`, `eth0.4`, `eth0.5` (Switch Ports 1–3) as LAN (`br-lan`, `192.168.1.1/24`)** — plain Linux Ethernet devices easily reassignable in LuCI/UCI.
  - **Zero-`configd` Per-Unit Factory MAC & RF Calibration (`usr/libexec/fx3060/factory-config.uc`):** Pure `ucode` decoder for `/config/config_hs.xml` (XOR key `tmcomtec`), verified byte-for-byte against stock cold-boot `iwpriv flash_set` logs under `qemu-aarch64`. Derives per-unit factory MACs (`LAN=base+0`, `WLAN0=base+1`, `WLAN1=base+7`, `WAN=base+15`), country code, eFEM types, and replays `xcap`/`thermalA..D`/`tssi`/`rx_gain`/`para_path` via `iwpriv` during `S11fx3060-hw` before `netifd`/`wpad` start.
  - **Safe Hardware Bring-Up (`S11fx3060-hw`) & Trial-Boot Commit (`S95fx3060-commit`):** Powers up `RTL8221B` (`/proc/rtl8221b/phy`), internal GbE Ports 1–3 (`BMCR 0x1140`), remaps ports `4,1,2,3 -> eth0.2..eth0.5`, configures `LED_EPHY0..3`, 4-core RPS, FleetConntrack (`hwnat=0` safe default, `wan_port_mask=0x10`), IPv6-safe `fw3` `DROP` WAN/defaults (avoiding missing `CONFIG_IP6_NF_TARGET_REJECT`), hotplug-race-safe first-boot UCI wireless bootstrap (guarded by `/etc/fx3060/.wireless_bootstrapped` so `10-wifi-detect` cannot bypass `macaddr_base` + `macaddr` + `ifname='wlan0'/'wlan1'` assignment), and late `S95fx3060-commit` trial-boot commit (preserving untouched Stock Bank 0 rollback via U-Boot's 60s HW watchdog).
- [x] **Massive Flash Savings & Offline Verification (`86/86 PASS`):**
  - **Path B `rootfs.squashfs`:** **`8,851,456` bytes (`8.44 MiB`)** — down from `22.50 MiB` in Path A, leaving **`17,432,576` bytes (`16.62 MiB`) spare headroom** inside untouched `ubi_r1` (`25.07 MiB`)!
  - **Built Artifacts on `mint` (`/mnt/dpn-fx3060v/bin/`):**
    - `OpenWrt-FX3060V-r0-25.12.6-dlink_dpn-fx3060v-b1-factory.bin` (`12,677,120` B)
    - `OpenWrt-FX3060V-r0-25.12.6-dlink_dpn-fx3060v-b1-sysupgrade.bin` (`12,667,358` B)
  - **Offline Test Suite (`openwrt-b1/tests/run.sh`):** **90/90 passing** (strict `shellcheck`, LF/SPDX lint, `03_fx3060_bootenv`, `75_fx3060_rootfs_data`, `fx3060-boot`, `S95fx3060-commit`, `firstboot`, `hw-init` `bootstrap_wireless_uci` hotplug-race & idempotency tests, 8-scenario `fwu.sh`, `platform_check_image`/`platform_pre_upgrade`, `qemu-aarch64` `factory-config.uc` XOR/fallback tests, `qemu-aarch64` standalone glibc helpers `nv`/`iwpriv`/`ubiupdatevol`/`ubimkvol` + ELF `NEEDED` audit, `qemu-aarch64` `iptables-zz-legacy`/`wpad`/`fw3`, `openssl cms` PKCS#7 `regulatory.db`/`regulatory.db.p7s` signature match check, flat module + `eth0`/`nas0` CPU port + bridge hotplugs + `modules.builtin` omission + `patch-wifi6.py` check, `dumpimage`, `dtc`, `fwtool`, `sha256sums`).
- **Stage 5 (Pure Native Path B Live Flash & Clean Cold-Boot Verification) — COMPLETE (2026-11-30):**
  - **Flashed onto Bank 1 (`ubi_DTB1`, `ubi_k1`, `ubi_r1`) via Stock Bank 0 `fwu_starter.sh 1` (`FWU_RC=0`), keeping Stock `DPN-FX3060V_V2.0.2` permanently untouched on Bank 0.**
  - **Live Hardware Quirks Solved & Baked Into `openwrt-b1/`:**
    1. **Direct `insmod` in `hw-init`:** OpenWrt `kmodloader` `modprobe` chokes on stock `modules.builtin` (`cannot find modinfo path of module - configs`); direct `insmod /lib/modules/$(uname -r)/<mod>.ko` loads all 10 minimal Path B modules cleanly.
    2. **`eth0.2..eth0.5` → `lan1..lan4` Rename:** `ca-ne` creates non-VLAN netdevs literally named `eth0.2..eth0.5`, which OpenWrt `netifd` misparses as 802.1Q VLANs on `eth0` (`DEVICE_CLAIM_FAILED`). Renaming them to `lan1..lan4` in `hw-init` before `netifd` starts resolves this cleanly.
    3. **Dual Taurus L3QM CPU Rings (`eth0` + `nas0`):** `ca-ne` + `fc_8277c` maps `L3FE-LAN` RX to L3QM CPU Port 0 (`eth0`, also required UP for `ca_ni_multi_lan_dev_open` on `lan1..lan4`) and `L3FE-WAN` RX (`wan_port_mask=0x10`) to L3QM CPU Port 1 (`nas0`). Leaving `nas0` DOWN stalls `cpu 1-0` at `Max-Buf=672` and tail-drops all 2.5GbE WAN RX! Both `eth0` (`cpu_eth0`) and `nas0` (`cpu_nas0`) are brought UP in `hw-init` and kept UP via `proto='none'` in UCI.
    4. **Stock `5.10.70` `CONFIG_BRIDGE_VLAN_FILTERING=n` vs `netifd`:** OpenWrt 25.12 `netifd` `RTM_NEWLINK` bridge creation fails with `DEVICE_CLAIM_FAILED` on stock `5.10.70` because `CONFIG_BRIDGE_VLAN_FILTERING` is disabled. Removing the `netifd` `type='bridge'` section in `90-fx3060-defaults` and creating `br-lan` via `brctl` in `/etc/hotplug.d/iface/00-fx3060-cpu` (reading `fx3060.hw.lan_ports`, default `lan2 lan3 lan4`) once `cpu_eth0` fires `ifup` lets `netifd` automatically claim `br-lan` as `"up": true, 192.168.1.1/24` on every cold boot and `network restart`.
    5. **No Per-Port UCI `macaddr` Stanzas on `lan2..lan4`:** `hw-init` already assigns factory MACs to `eth0`, `lan2..lan4`, and `lan1` before `netifd` starts; omitting `ucidef_set_interface_macaddr` in `01_fx3060_b1` avoids `ca_ni_set_mac_address()` conflicts in `netifd`.
  - **100% Hands-Free Virgin Cold-Boot Verification Results:**
    - `overlayfs:/overlay` (`27.8M`, `/dev/ubi0_120`) mounted on Boot #1; `S95fx3060-commit` auto-committed Bank 1 (`sw_commit=1`, `sw_active=1`, `sw_tryactive=2`; `fx3060-boot status` confirms `[ OK ] bank 0 preserves stock firmware (DPN-FX3060V_V2.0.2)`).
    - Zero `/rtk` directory; exactly 10 minimal `5.10.70` `.ko` modules loaded.
    - `br-lan` (`192.168.1.1/24` + IPv6 ULA, `lan2..lan4`) UP automatically; LuCI (`http://192.168.1.1/`) live.
    - 2.5GbE WAN (`lan1`) pulled DHCP automatically (`192.168.0.158`, gw `192.168.0.1`), `ping 1.1.1.1` = `8.11 ms` (0% loss); end-to-end LAN → `fw3` NAT → 2.5GbE WAN → `1.1.1.1` = `7.67 ms` (3/3, 0% loss).
    - Native UCI `/etc/config/wireless` auto-bootstrapped with factory MACs, `country='MY'`, `HE80` (ch 36) / `HE20` (ch 6), `wlan0`/`wlan1` (both AX3000 APs verified `AP-ENABLED` via native `hostapd.uc` + `br-lan`, default disabled per OpenWrt first-boot security until configured in LuCI).
- **Stage 6 (Post-Bringup Polish Backlog — User-Reported 2026-11-30):**
  1. **[DONE] IPv6 (`wan6` + `fw3` + LAN IPv6) (2026-12-01):**
     - **Root cause:** Stock `5.10.70` has `# CONFIG_IP6_NF_TARGET_REJECT is not set`, so OpenWrt `fw3` unconditionally emitting `-j REJECT` rules in the IPv6 `filter` table caused `ip6tc_commit()` to abort and leave IPv6 `INPUT`/`FORWARD`/`OUTPUT` policies at `DROP` with empty chains (`Failed to send RS (Operation not permitted)`).
     - **Fix:** Wrapped `/sbin/fw3` (`openwrt-b1/files/usr/libexec/fx3060/fw3`, installed by `assemble.sh` with `/sbin/fw3.bin`) so `start`/`reload`/`restart` runs `fw3.bin`, flushes only IPv6 `filter`/`mangle`/`raw`, and replays `fw3.bin -6 print | sed 's/-j REJECT.*/-j DROP/' | sh`. Configured `dhcp.lan` (`ra`/`dhcpv6`/`ndp='hybrid'`) and `dhcp.wan6` (`master='1'`, `relay`) in `90-fx3060-defaults` so LAN clients receive IPv6 both with PD and behind `/64` SLAAC-only upstreams. Verified live on router (`wan6` `2001:d08:e5:e47:4286:cbff:feb9:1c0f/64`, `ping6 2606:4700:4700::1111` 0% loss) and LAN client `mint` (`enp3s0` global IPv6 + `ping6` 0% loss).
  2. **[DONE] Default LED Mapping & Interactive Physical Identification:**
     - Mapped all 15 `/sys/class/leds/*` entries interactively on live B1 hardware:
       - `LED_PWR_G` → **Power** (green) — `default-on` (solid on)
       - `LED_PPP_G` → **Internet** (green) — `netdev` `lan1` (`link tx rx`)
       - `LED_EPHY0` → **2.5GE** (PCB `LAN0`, green) — `netdev` `lan1` (`link tx rx`)
       - `LED_EPHY1` → **LAN2** (PCB `LAN1`, green) — `netdev` `lan2` (`link tx rx`)
       - `LED_EPHY2` → **LAN3** (PCB `LAN2`, green) — `netdev` `lan3` (`link tx rx`)
       - `LED_EPHY3` → **LAN4** (PCB `LAN3`, green) — `netdev` `lan4` (`link tx rx`)
       - `LED_LOS` → **LOS** (red) — `none` (off in Ethernet WAN mode)
       - `LED_PON` → **PON** (green) — `none` (off in Ethernet WAN mode)
       - `LED_FXS` → **TEL** (green) — `none` (off)
       - `LED_FXS_NET` → **VOIP** (green) — `none` (off)
       - `LED_WPS_G` → **WPS** (green) — `none` (off)
       - `LED_FXS1` & `LED_8221B_P4_0..2` → unpopulated / not wired to visible LEDs
       - **2.4G / 5G Wi-Fi** (green) → hardware-driven directly by `rtk_wifi6` PCIe cards (not sysfs)
     - Applied live via UCI `system.led_*` + `/etc/init.d/led restart` and baked into `openwrt-b1/files/etc/uci-defaults/90-fx3060-defaults`.
     - **DTB LED sysfs note (2026-12-01):** Live testing confirmed B1 U-Boot boots the stock FIT/`ubi_DTB0` DTB rather than `ubi_DTB1`, so `/sys/class/leds/` retains stock `LED_*` sysfs names; `90-fx3060-defaults` maps directly to `LED_*` (`ef99a92`).
  3. **[DONE] LuCI Overview Port Status Speeds & Bridge Zone Bar (2026-12-01):**
     - **Root cause:** `ca-ne.ko` / `rt_port` reports `10M Half` for link-down switch ports (`lan2`, `lan4`) and `10M Full` for Port 4 (`lan1`, external `RTL8221B` 2.5G PHY), while LuCI `29_ports.js` `formatSpeed()` checked `(speed>0)&&duplex` before `!carrier`. Also, because `br-lan` is created via `brctl` (no UCI bridge `device` section), `buildInterfaceMapping()` did not associate `lan2`–`lan4` with the `lan` zone.
     - **Fix:** Added `openwrt-b1/scripts/patch-luci-ports.py` (invoked in `assemble.sh` on `29_ports.js`) to check `!carrier` first (`no link`), read `/var/run/lan1_speed` (populated by `10-fx3060-wan-speed` with `luci-mod-status-index-ports` ACL in `luci-fx3060-ports.json`), and fall back to live `l3dev.getPorts()` for `br-lan` zone mapping.
  4. **[DONE] 5 GHz / 2.4 GHz Wi-Fi Driver-Level Stability & 160 MHz DFS (2026-12-01):**
     - **Root cause 1 (6s reset loop):** OpenWrt `wifi-scripts` defaults to `bss_load_update_period=60` (every `60 × 100 TU = 6.144 s`), causing `hostapd` to call `change_beacon`, which Realtek `rtk_wifi6.ko` (`cfg80211_rtw_change_beacon`) implements via a full `rtw_ap_chbw_decision` + `rtw_phl_ru_set_ch_bw` reset (`PHL: ERROR wifi_role idx(0)`). Setting `bss_load_update_period='0'` on `default_radio0`/`default_radio1` in `hw-init` completely eliminated the 6s loop (`0` kernel warnings).
     - **Root cause 2 (5 GHz invisibility / `[WEP][ESS]`):** Inside `_update_beacon()` (`rtk_wifi6.ko` `.text+0x0cf35c`), Realtek unconditionally added `+3` bytes past `Supported Rates` assuming a 3-byte `DS Parameter Set` IE (`03 01 <ch>`) always follows. That works on 2.4 GHz, but on 5 GHz (`hostapd` omits DS Params) it spliced the 6-byte TIM IE (`05 04 ...`) directly into the middle of the Country IE (`4d [05 04 00 02 00 00] 59 20 ...`), shifting and corrupting Country/RSN/HT/VHT/HE IEs so clients parsed `[WEP][ESS]` and hid it. Added `openwrt-b1/scripts/patch-wifi6.py` (invoked in `assemble.sh`) to add `+3` only when `next_tag == 3` (`WLAN_EID_DS_PARAMS`). Verified live on `mint`: `wlan0` (`dlink-1C00`) reports `[WPA2-PSK-CCMP][ESS][UTF-8]`, `270 Mbit/s` / `est_throughput=390001`, clean IEs.
     - **Root cause 3 (`Tx-Power: 12 dBm`):** Disassembly of `cfg80211_rtw_get_txpower` (`0x212c4`) confirmed Realtek hardcoded `*dbm = 12` (`mov w0, #0xc`) in the `cfg80211` getter; actual hardware TX power uses calibrated `TXPWR_LMT.txt` + `TXPWR_ByRate.txt` (`powerpercent=100`, `30 dBm` reg cap).
     - **Root cause 4 (`modules.builtin` breaking `kmodloader rmmod`/`modprobe`):** Omitted stock `modules.builtin` in `assemble.sh` so `rmmod`/`modprobe` no longer fail with `cannot find modinfo path of module - configs`.
     - **160 MHz DFS (`HE160`) verified live:** `wlan0` on channel 36 `HE160` (`36-64`) completed the 60s `rtk_wifi6` internal DFS CAC (`chan_plan` `cac: 12 -> 0`), transitioned to `cur_bw=3` (`160 MHz`, center ch `50`), and scanned cleanly at `-28 dBm` on `mint`.
     - **Hotplug bridge persistence:** Added `openwrt-b1/files/etc/hotplug.d/net/20-fx3060-wifi-bridge` so `wlan*` auto-attaches to `br-lan` on radio restarts.
     - *(Remaining operational note: `wifi reload` only soft-reloads `hostapd` without changing DFS channels; `wifi down radio0 && wifi up radio0` performs a hard channel/BW switch. Also avoid enabling `802.11r` (`FT-SAE`) with `ft_psk_generate_local=0` on WPA3-SAE, which causes Android clients to fail 4-way handshake.)*
  5. **[DONE] Hardware NAT Offload (`hwnat=1`), 4-Core IRQ Split & Physical Buttons (2026-12-01):**
     - **Taurus L3FE/FC hardware offload (`hwnat=1`):** Verified live on IPv4 + IPv6 TCP/UDP flows (`235` active `path5` hardware flows, `0` overflows) directly between 2.5G WAN (`Port 4`) and `wlan0` (`MAC_PORT 0x12`), with `1.3–1.4 Gbps` Wi-Fi 6 throughput on AX211/phone (`1.2 Gbps` simultaneous bidirectional) and `~61 °C` idle / `~75 °C` peak load. Baked `option hwnat '1'` into `openwrt-b1/files/etc/config/fx3060` and `hw-init`. *(Note: leave `/proc/fc/ctrl/smp_dispatch_wifi_tx` at default `mode 0`; `mode 3` RSS causes `rtk_wifi6` TX lock stalls under dual-client `-R` load.)*
     - **4-Core IRQ affinity split (in `hw-init` `apply_rps()`):** Dynamically pins `l2tp_cpu#0x12` (FC→Wi-Fi TX ring) → CPU 0, `eth0`/`nas0` → CPU 1, 1st `cortina-pcie` (`wlan0` 5G) → CPU 2, and 2nd `cortina-pcie` (`wlan1` 2.4G) → CPU 3.
     - **Physical buttons (`fx3060-buttons` + `buttons.uc`):** Added `openwrt-b1/files/usr/libexec/fx3060/buttons.uc` + `/etc/init.d/fx3060-buttons` (`S96fx3060-buttons`) to bridge stock `5.10.70` `gpio-keys` (`/dev/input/event0` via `dd bs=24` to avoid musl `fread` 1024-byte `EINVAL`) to `/etc/rc.button/{reset,wps,rfkill}` (`0x198`, `0x211`, `0x0ee`).
     - **LuCI protocol & build verification:** Added `luci-proto-ipv6` and `luci-proto-ppp` to `build.conf`; fixed `luci-fx3060-ports.json` ACL attachment to `luci-mod-status-index-ports`; rebuilt factory/sysupgrade images on `mint` (`95/95` offline tests pass).

   6. **[DONE] `luci-app-fx3060`, Same-Bank `sysupgrade`, SER L2 Self-Heal & Auto WAN/LAN Sync (2026-12-02..04):**
      - **Power-safe same-bank `sysupgrade` (`lib/upgrade/platform.sh`):** When Bank 0 holds Stock (`DPN-FX3060V_*`), `sysupgrade` automatically preserves Bank 0, arms Bank 0 (`sw_commit=0, sw_active=0`) before flashing, and updates Bank 1 in-place from `stage2` RAM (`tmpfs`) with config retention. Verified live twice (65s round-trip, Bank 0 untouched).
      - **Standalone `luci-app-fx3060` (System → FX3060 Hardware):** 4 tabs (Overview & Thermals with RAM-only `fx3060-tempmon` SVG temperature chart, Hardware & Offload, Wi-Fi 6 5 GHz & 2.4 GHz driver MIBs including `ofdma_enable`, `txbf`, `txbf_mu`, `twt_enable`, `ldpc`, `stbc`, `ampdu`, `amsdu`, `powerpercent`, `tx_mode`, plus developer-warned `antdiv`).
      - **SER L2 Self-Heal & Live Port 4 Speed Tracker (`fx3060-ser` / `ser-watch`):** Event-driven `logread -f` watcher that automatically detects `MSG_EVT_SER_L2_RESET_DONE` and re-syncs only the affected radio (`8852c`→`radio0`, `8192xb`→`radio1`) with 60s cooldown, AND updates `/var/run/lan1_speed` instantaneously on every `Ethernet Port 4 Link UP` event (WAN or LAN, verified 2.5G HiSGMII on RTL8156BG).
      - **Automatic WAN/LAN port sync (`hw-init` + `00-fx3060-cpu`):** `wan_port_mask='auto'` and `lan_ports='auto'` dynamically derive FleetConntrack `wan_port_mask` and `br-lan` bridge ports from `network.wan.device` whenever WAN is reassigned in LuCI.
      - **Full `wpad-mbedtls`:** Swapped `wpad-basic-mbedtls` → `wpad-mbedtls` in `build.conf` (`101/101` tests pass).
   7. **[TODO / NEXT SESSION] Fix WPA3-SAE Cached-PMKID Reconnects on Android Wi-Fi 7 (`rtk_wifi6.ko` + `hostapd 2.12`):**
      - **Symptom:** On Qualcomm FastConnect 7800 Android phones (POCO F7 Pro), fresh WPA3-SAE connect (`SAE Commit/Confirm` → 4-way handshake) succeeds in `<50 ms`, but subsequent reconnects/band switches use cached SAE PMKID (`Open Auth + PMKID` skipping SAE Commit/Confirm) and fail `1/4 msg of 4-Way Handshake` (`EAPOL-Key timeout`, `dmesg`: `PHL: ERROR phl_update_media_status STA (MAC_ID:X) had connected`).
      - **Already ruled out:** `beacon_prot=0` (now defaulted in `hw-init`), `okc=0` + `disable_pmksa_caching=1` (causes 0ms reject; Android won't fall back to SAE), `ieee80211k=0` / `bss_transition=0`, and `sae-mixed` (`ieee80211w=1`).
      - **Confirmed working baseline:** `encryption='psk2'` (WPA2-PSK, AES/CCMP) is 10/10 rock-solid across all reconnects.
      - **Next debugging step:** Temporarily load `rtk_wifi6.ko` with `rtw_drv_log_level=4` during a cached-PMKID reconnect and disassemble `rtk_wifi6.ko` around `phl_update_media_status` / `cfg80211_rtw_*` / `EAPOL` TX (and compare against stock `V2.0.2`'s vendor `hostapd 2.9`) to see whether a surgical `.ko` patch (like `patch-wifi6.py`) or `hostapd` workaround fixes WPA3-SAE PMKSA caching cleanly.
