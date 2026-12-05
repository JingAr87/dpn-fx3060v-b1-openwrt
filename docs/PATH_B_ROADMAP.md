# D-Link DPN-FX3060V (B1) — Path B Roadmap (Pure Native OpenWrt)

## 1. End Goal

Boot a **pure native OpenWrt 25.12+ rootfs** directly on the B1's `5.10.70` kernel and minimal hardware `.ko` modules — **completely eliminating** the `/rtk` glibc chroot (`configd`, `boa`, `startup`, `systemd`, `VoIP_maserati`, `ramonitor`, `smuxctl`, stock `dnsmasq` 2.45, stock `hostapd`) while keeping:

- Full **2.5GbE LAN1** (`RTL8221B-VB`) + **3x 1GbE LAN2-4** managed natively by OpenWrt `netifd` (bridge, VLANs, DHCP, static leases, firewall/iptables)
- Full **AX3000 Wi-Fi 6** (`RTL8852CE` 5 GHz + `RTL8192XBE` 2.4 GHz) managed natively by OpenWrt `hostapd` / `mac80211`/`nl80211` UCI wireless
- **Optional** GPON / Fiber module pack (only loaded if/when GPON is desired later)
- Massive flash savings: dropping `/rtk` (~20 MiB XZ) shrinks rootfs to **~8-10 MiB**, leaving huge room inside `ubi_r1` (25.1 MiB) and 95.4 MiB free on `ubi0`.

## 2. Offline B1 Driver & ABI Audit (Already Verified from Stock `V2.0.2`)

Static analysis of our verified B1 `ubi0_3_r0.bin`, `kernel_config.gz`, and uncut cold-boot UART log revealed several major wins for Path B:

### 2.1 Minimal Hardware Module Dependency Graph & Exact Init Sequence (No `configd` Required!)

All B1 modules have `vermagic: 5.10.70 SMP mod_unload aarch64` with `CONFIG_MODVERSIONS` disabled. Verified directly from `stock_r0` ELF/module inspection and our uncut 5,864-line cold-boot UART log:

1. **Taurus Switch & Network Engine (`eth0`, `eth0.2`..`eth0.8`, `nas0`):**
   - `ca-plat-kernel.ko` -> `libscfg.ko` -> `ca-ne.ko` -> `ca-rtk.ko`
   - **External file dependency:** `/config/scfg.txt` and `/config/default_scfg.txt` (read by `libscfg.ko` during probe; static board config from stock `/etc/scfg.txt` + `ubi_Config`).
   - **Boot safety requirement:** set `/proc/sys/net/ipv6/conf/default/disable_ipv6 = 1` before `modprobe ca-rtk` / `ca-ne` to prevent MLD TX during probe.
   - **Default `ca-ne` port mapping (measured from cold-boot kernel log):**
     - `eth0.2 -> port 0` (unused on B1!), `eth0.3 -> port 1` (LAN2), `eth0.4 -> port 2` (LAN3), `eth0.5 -> port 3` (LAN4), `eth0.6 -> port 6` (PON), `eth0.7 -> port 4` (LAN1 2.5G), `eth0.8 -> port 5` (disabled), `nas0 -> port 7`.
   - **Runtime port remapping via `/proc/eth_nic/dev_port_mapping`:**
     - Stock Ethernet-WAN mode runs `echo "4 nas0" > /proc/eth_nic/dev_port_mapping` + `echo "1 eth0.3"`, `echo "2 eth0.4"`, `echo "3 eth0.5"`.
     - For unified LAN1..LAN4 naming in `drivers_only` / Path B, write `echo "4 eth0.2" > /proc/eth_nic/dev_port_mapping` (plus `1 eth0.3`, `2 eth0.4`, `3 eth0.5`) so `eth0.2..eth0.5` map 1:1 to front-panel `LAN1 (2.5G)..LAN4 (1G)` (or map port 4 to `nas0` if using dedicated WAN naming).
2. **Hardware NAT / FleetConntrack (Optional / Tunable):**
   - `fc_8277c.ko` (depends: `ca-ne`) and `fc_mgr.ko` (depends: `fc_8277c`).
   - Can be toggled at runtime via `/proc/fc/ctrl/hwnat` (`0` = pure Linux CPU forwarding/QoS, `1` = hardware-offloaded line-rate 2.5G forwarding) and WAN port bitmask via `/proc/fc/ctrl/wan_port_mask` (stock uses `0x10` = bit 4 = Port 4 for 2.5G Ethernet WAN).
3. **2.5GbE External PHY (`RTL8221B-VB` on Switch Port 4 / LAN1):**
   - `rtl8221b.ko` (depends: `ca-ne`) -> `extGphy.ko` (depends: `ca-ne`, `rtl8221b`).
   - Self-initializes from the DTB (`extGphy: rtk_ext_gphy_probe with .dts`, PHY addr 7, C45, HiSGMII/SGMII on Port 4) and registers `/sys/class/leds/LED_8221B_P4_{0,1,2}` without any vendor daemon!
   - **Critical cold-boot quirk discovered:** `rtl8221b.ko` leaves PHY addr 7 **powered down** (`rtl8221b: Disable phy (addr7)`) after probe and creates 3 proc files under `/proc/rtl8221b/`: `help`, `link_status`, and `rtl8221b`. Power it up cleanly with:
     ```sh
     echo power_up > /proc/rtl8221b/rtl8221b
     ```
4. **Wi-Fi 6 Radios (`RTL8852CE` 5 GHz + `RTL8192XBE` 2.4 GHz):**
   - `cfg80211.ko` -> `rtk_wifi6.ko`
   - **Exact B1 module parameters** (verified via `modinfo rtk_wifi6.ko` + `wifi_modutils.sh` + MIB `HW_WLAN0_FEM_TYPE`/`HW_WLAN1_FEM_TYPE`):
     ```sh
     modprobe rtk_wifi6 rtw_drv_log_level=0 rtw_vht_enable=2 rtw_he_enable=2 \
         rtw_phy_file_path=/etc/conf/ wlan0_efem_type=238 wlan1_efem_type=238
     ```
   - **External file dependencies:** `/lib/firmware/regulatory.db*` and `/etc/conf/{rtl8852ce,rtl8192xbe}/RFE54/` (`RTK66587_BPF`, `RTK66287`).
   - **Critical cold-boot discovery — Per-unit Factory RF Calibration (`iwpriv flash_set`):**
     - Before starting `hostapd`, stock `startup` pushes per-unit factory RF calibration from `ubi_Config`'s encoded `/var/config/config_hs.xml` into `wlan0` and `wlan1` via `/bin/iwpriv wlan{0,1} flash_set`:
       `xcap`, `thermalA..D`, `2G_cck_tssi_A..D`, `2G_bw40_1s_tssi_A..D`, `5G_bw40_1s_tssi_A..D`, `2G_rx_gain_cck`, `2G_rx_gain_ofdm`, `5G_rx_gain_low`, `5G_rx_gain_high`, and **`para_path=/etc/conf/`**, followed by driver MIB defaults (`antdiv=0`, `ofdma_enable=1`, `txbf=1`, `txbf_auto_snd=1`, `tx_mode=2`, `powerpercent=100`).
     - Because `config_hs.xml` is XOR/encoded on `ubi_Config`, `/usr/sbin/pathb-capture` exports the non-secret `HW_WLAN[01]_*` calibration values while booted in Path A so Path B can replay them cleanly via `iwpriv` with zero `configd`!
   - **HUGE Path B discovery:** `rtk_wifi6.ko` registers standard Linux **`cfg80211` / `nl80211`** wiphy ops (`cfg80211_rtw_*`), and stock `/etc/conf/hapd_wpa2-5g.conf` / `/bin/hostapd` drives it with **pure standard `driver=nl80211`** (zero proprietary Realtek `hostapd` options)!
5. **Standalone Zero-`configd` Vendor Tools & Board Power/LED Init (Verified via `readelf -d` + `board_init.sh` + `rps.sh`):**
   - `/bin/nv` depends ONLY on `libc.so.6` (and `/etc/scripts/fw_loaded.sh` calls only `nv`, so trial-boot commit works in `drivers_only`!).
   - `/bin/iwpriv` depends ONLY on `libiw.so.29` + `libc.so.6`.
   - `/bin/diag` depends ONLY on `librtk.so` + `libpthread.so.0` + `libc.so.6` (direct kernel ioctl/netlink, zero `configd`).
   - **Power savings & LEDs (`board_init.sh`):** `echo 1 > /proc/realtek/8277x_POWER_DOWN_UNUSED_UNIT` (powers down unused PE1 offload CPU & PCIe2 clock), `echo cfg_xfi0_10g > /proc/realtek/g3_phy_ctrl_bit_clr` + `cfg_xfi1_10g` (resets unused 10G XFI SerDes), and `eth0.2..eth0.5` -> `/sys/class/leds/LED_EPHY{0..3}/device_name`.
   - **RPS tuning (`rps.sh`):** 4-core affinity mask `rps_cpus=b` and `rps_flow_cnt=4096` on `eth0.2..eth0.5` / `nas0`.
6. **Optional GPON Stack (Deferred / On-Demand):**
   - `omcidrv.ko` -> `pf_rt_fc.ko` + `/etc/serdes/pon_serdes_gpon*.txt` + `rtkbosa` (`rtkbosa_k.bin` calibration from `ubi_Config`) + `omci_app`.
   - Not required for Ethernet-WAN / AP / Router operation; can stay as an optional Path B package.

### 2.2 Stock `5.10.70` Kernel Capabilities & Known Gaps for Path B

Measured from our extracted `kernel_config.gz`:

| Feature | Stock `5.10.70` Status | Impact on Path B |
|---|---|---|
| `CONFIG_OVERLAY_FS`, `CONFIG_UBIFS_FS`, `CONFIG_SQUASHFS_XZ` | `=y` | Full native OpenWrt SquashFS + UBIFS overlay works out of the box |
| `CONFIG_BRIDGE`, `CONFIG_BRIDGE_NETFILTER`, `CONFIG_VLAN_8021Q` | `=y` | Native OpenWrt `netifd` `br-lan` + 802.1Q VLANs work |
| `CONFIG_IP_NF_IPTABLES`, `CONFIG_IP6_NF_IPTABLES`, `xt_*` | `=y` | Use OpenWrt `firewall3` / `iptables-legacy` (NOT `firewall4`/`nftables`) |
| `CONFIG_NF_TABLES` | **not set** | `firewall4` cannot run on stock 5.10.70; Path B uses `iptables-legacy` + `fw3` or custom scripts (unless a custom 5.10.x LUNA kernel is built later) |
| `CONFIG_WIREGUARD`, `CONFIG_NET_SCH_CAKE`, `CONFIG_TUN` | **not set** | Out-of-tree `.ko` build against LUNA `linux-5.10.x` (no `CONFIG_MODVERSIONS` makes out-of-tree modules straightforward!) |
| `CONFIG_CFG80211` | `=m` | `rtk_wifi6.ko` plugs directly into `cfg80211` / `nl80211` |

## 3. Step-by-Step Transition Plan (Path A -> Path B)

### Phase 1 — Capture Live B1 Baseline in Path A (First Boot with UART)
1. Boot Path A (`vendor.mode=full`) on Bank 1 with UART attached.
2. Verify all hardware works (2.5GbE LAN1, 1GbE LAN2-4, 5 GHz + 2.4 GHz Wi-Fi 6, LuCI, SSH).
3. Run `/usr/sbin/pathb-capture` and pull `/tmp/pathb-recon-*.tar.gz` to `mint`.
4. Inspect captured:
   - `iw_list.txt` & `iw_dev.txt`: confirm exact wiphy names, HE/VHT capabilities, and interface types exposed by `rtk_wifi6.ko`.
   - `hostapd/hostapd.conf.wlan{0,1}`: inspect exact options stock `hostapd` passes to `rtk_wifi6.ko` (stock names runtime configs `/var/hostapd.conf.wlan0` and `/var/hostapd.conf.wlan1`; passphrases, PSKs, SAE passwords, RADIUS secrets, and WPS PINs are automatically redacted).
   - `ip_link.txt` & `proc_rtk_smux.txt` & `diag_port_status.txt`: verify whether `eth0.2`..`eth0.5` pass traffic directly when added to a plain Linux bridge (`br-lan`) without `smuxdev.ko` / `smuxctl` rules!
   - `leds.txt`: exact `netdev` LED triggers for `LED_EPHY0..3` and `LED_PWR_G`.

### Phase 2 — Live Staging Test Using `vendor.mode=drivers_only` (Still on Path A Image!)
1. Flip UCI on Bank 1:
   ```sh
   uci set fx3060.vendor.mode='drivers_only'
   uci commit fx3060
   ```
2. Configure native OpenWrt `/etc/config/network` (`br-lan` on `eth0.2 eth0.3 eth0.4 eth0.5`, static IP `192.168.1.1`) and reboot with UART connected.
3. Verify **zero vendor daemons running** (`ps w` shows only OpenWrt `procd`/`ubusd`/`netifd`/`dropbear`/`uhttpd`):
   - Test 2.5GbE link negotiation & throughput on `eth0.2` (LAN1) and 1GbE on `eth0.3..eth0.5` (LAN2-4).
   - Test `iw dev` + native OpenWrt `wpad-openssl` / `hostapd` against `wlan0` (`RTL8852CE`) and `wlan1` (`RTL8192XBE`).
   - Test WAN routing & NAT with `iptables-legacy` + `/proc/fc/ctrl/hwnat` (`0` vs `1`).
   - If anything fails, revert via UART (`uci set fx3060.vendor.mode='full' && uci commit && reboot`) or fall back to untouched Stock Bank 0!

### Phase 3 — Pure Native Path B Image Build
Once Phase 2 proves every subsystem works cleanly under `drivers_only`:
1. Strip the `/rtk` chroot completely! Extract ONLY the minimal verified hardware payload (~7-8 MiB compressed) into native `/lib/modules/5.10.70/`, `/lib/firmware/`, `/etc/conf/{rtl8852ce,rtl8192xbe}/RFE54/`, `/etc/serdes/`, `/config/scfg.txt`, and (optionally) standalone glibc-free or minimal `nv`/`diag` helpers.
2. Add native OpenWrt `dnsmasq`, `odhcpd`, `wpad-openssl` (or `hostapd-openssl`), `iptables-legacy` / `firewall`, `luci-mod-network`, and `ppp`/`ppp-mod-pppoe` into the pure OpenWrt 25.12 image.
3. Keep Bank 0 Stock intact while iterating on Bank 1 — and optionally build out-of-tree `wireguard.ko`, `sch_cake.ko`, and `tun.ko` against the `5.10.70` ABI!
