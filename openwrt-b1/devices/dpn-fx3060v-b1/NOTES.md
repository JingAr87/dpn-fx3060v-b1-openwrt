# D-Link DPN-FX3060V (B1) — Measured Hardware Facts

All values in `device.conf` were measured directly on our Hardware Revision B1
unit running stock firmware `DPN-FX3060V_V2.0.2 -- Sun Jan 14 18:44:00 CST 2024`
via live shell inspection, full flash/UBI dumps, and an uncut cold-boot UART log.

## SoC, Boot & Security

| Property | Measured Value |
|---|---|
| SoC | Realtek `RTL9607DQ` / `RTL8277C` ("Taurus" `TAURUS_TAPEOUT_2_0`), 4x Cortex-A55 @ 1000 MHz |
| Device Tree | `model = "Realtek Taurus ENG Board"`, `compatible = "realtek,taurus"` (not unique to B1) |
| RAM | 512 MiB DDR3-1866 (`933 MHz`, 16-bit, `MemTotal: 459132 kB`) |
| SPI-NAND | Winbond `W25N02KVZEIE` (`0xEFAA22`), 256 MiB, 2 KiB page, 128 KiB PEB, 124 KiB LEB |
| Bootloader | ATF BL1/BL2 (`ROTPK undeployed`, `AES Key undeployed`) + BL31 + U-Boot `2020.01` (`TAURUS#`, unlocked, unsigned FIT) |
| Stock Kernel | Linux `5.10.70` `aarch64` SMP (`vermagic: 5.10.70 SMP mod_unload aarch64`, `CONFIG_MODVERSIONS` disabled) |

## Switch & Ethernet Port Mapping

Stock MIB `PORT_REMAPPING="04,01,02,03"`:

| Switch Port | Front Label | Linux Interface | PHY ID (Page 0 Reg 2/3) | Notes |
|---|---|---|---|---|
| 4 | LAN1 (2.5GbE) | `eth0.2` / `nas0` | `0x001c 0xc849` | External `RTL8221B-VB` at MDIO `0x07`, HiSGMII (`rtl8221b.ko` + `extGphy.ko`) |
| 1 | LAN2 (1GbE) | `eth0.3` | `0x001c 0xcac4` | Internal GbE PHY |
| 2 | LAN3 (1GbE) | `eth0.4` | `0x001c 0xcac4` | Internal GbE PHY |
| 3 | LAN4 (1GbE) | `eth0.5` | `0x001c 0xcac4` | Internal GbE PHY |
| 0 | (unpopulated) | — | `0x001c 0xcac4` | Internal GbE PHY unused on B1 |
| 5 | (disabled) | — | `0x001c 0xc849` | `ENABLE=0`, MDIO base `0x00` aliases broadcast to `RTL8221B` |
| 6 | GPON/XGE | — | `0xffff 0xffff` | Internal PON MAC (`CFG_ID_PHY_INTERFACE=0x08`) |

## Wi-Fi 6 Radios

- **PCIe0 (`0000:01:00.0`):** `0x10ec:0xc852` (`RTL8852CE`, 5 GHz AX, `RFE54` + `RTK66587_BPF` eFEM)
- **PCIe1 (`0001:01:00.0`):** `0x10ec:0x0192` (`RTL8192XBE`, 2.4 GHz AX, `RFE54` + `RTK66287` eFEM)
- **Driver:** `rtk_wifi6.ko` (depends on `cfg80211.ko`, registers standard `cfg80211`/`nl80211` wiphy ops; loaded with `rtw_drv_log_level=0 rtw_vht_enable=2 rtw_he_enable=2 wlan0_efem_type=238 wlan1_efem_type=238`).
- **RF Calibration Tables:** `/etc/conf/rtl8852ce/RFE54/` and `/etc/conf/rtl8192xbe/RFE54/` (mirrored to host `/etc/conf -> /rtk/etc/conf`).

## UBI Layout Differences vs. A1

- On B1 `V2.0.2`, `ubi_r0` (`mtd8`, `root=31:8`) and `ubi_r1` (`mtd11`, `root=31:11`) are **207 LEBs = `26,284,032` bytes (25.07 MiB)**, NOT 70 MiB like A1.
- `ubi0` has **788 LEBs (95.4 MiB)** of unallocated free space with 0 bad blocks.
- Stock `ubi0_2_k0` FIT size is `3,776,095` bytes; `ubi0_1_DTB0` FDT size is `28,457` bytes.
