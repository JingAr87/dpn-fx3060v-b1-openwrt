#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Assemble pure native Path B OpenWrt 25.12 rootfs with ONLY the minimal B1
# 5.10.70 kernel modules, /etc/conf PHL RF tables, SerDes tables, and 5
# standalone glibc helpers (no /rtk vendor chroot), then pack XZ SquashFS.

set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

if [ -z "${FAKEROOTKEY:-}" ]; then
	need fakeroot
	exec fakeroot -- "$0" "$@"
fi

need tar unsquashfs mksquashfs

[ -f "$BUILD_DIR/openwrt-rootfs.tar.gz" ] || die "missing openwrt-rootfs.tar.gz; run ./build.sh rootfs"
[ -f "$STOCK_DIR/rootfs" ] || die "missing stock rootfs; run ./build.sh stock"

STOCK_TREE="$BUILD_DIR/stock-extract"
rm -rf "$STAGE_DIR" "$STOCK_TREE"
mkdir -p "$STAGE_DIR"

log "unpacking OpenWrt 25.12 userland"
tar -xzpf "$BUILD_DIR/openwrt-rootfs.tar.gz" -C "$STAGE_DIR"

log "extracting minimal B1 5.10.70 hardware payload from stock rootfs (no /rtk chroot)"
unsquashfs -q -n -d "$STOCK_TREE" "$STOCK_DIR/rootfs" >/dev/null

R="$STAGE_DIR"

# Remove armsr EFI/ACPI leftovers and mismatched OpenWrt 6.x kernel modules
rm -f "$R/lib/preinit/01_sysinfo_acpi" "$R/lib/preinit/79_move_config"
for f in "$R"/etc/board.d/*; do
	[ -e "$f" ] || continue
	case "${f##*/}" in
		*fx3060*) ;;
		*) rm -f "$f" ;;
	esac
done
rm -rf "$R"/lib/modules/[0-9]* "$R"/etc/modules.d "$R"/etc/modules-boot.d

# 1) Minimal verified 5.10.70 kernel modules (Taurus switch, FC, RTL8221B 2.5G, Wi-Fi 6)
#    OpenWrt's /sbin/kmodloader globs /lib/modules/<kver>/*.ko flat (no subdirs)
#    and resolves depends= directly from each module's .modinfo ELF section.
KVER="5.10.70"
KSRC="$STOCK_TREE/lib/modules/$KVER"
KDST="$R/lib/modules/$KVER"
mkdir -p "$KDST"

KMODS=(
	extra/ca-plat-kernel.ko
	extra/libscfg.ko
	extra/ca-ne.ko
	extra/ca-rtk.ko
	kernel/drivers/net/ethernet/realtek/rtl8221B/rtl8221b.ko
	kernel/drivers/net/ethernet/realtek/extGphy.ko
	kernel/drivers/net/ethernet/realtek/rtl86900/FleetConntrackDriver/fc_8277c.ko
	kernel/drivers/net/ethernet/realtek/rtl86900/FleetConntrackDriver/fc_mgr.ko
	kernel/net/wireless/cfg80211.ko
	kernel/drivers/net/wireless/realtek/g6_wifi_driver/rtk_wifi6.ko
)
for m in "${KMODS[@]}"; do
	[ -f "$KSRC/$m" ] || die "missing required stock module: $m"
	cp -a "$KSRC/$m" "$KDST/$(basename "$m")"
done
# Omit stock modules.builtin: OpenWrt kmodloader modprobe/rmmod aborts on builtin entries
# whose separate .ko paths do not exist in the slim Path B module directory.
[ -f "$KSRC/modules.order" ] && cp -a "$KSRC/modules.order" "$KDST/modules.order"

# 1b) Opt-in GPON / OMCI kernel modules (NOT loaded at boot unless fx3060.gpon.enabled=1)
for gm in \
	"$STOCK_TREE/lib/modules/smuxdev.ko" \
	"$STOCK_TREE/lib/modules/omcidrv.ko" \
	"$STOCK_TREE/lib/modules/pf_rt_fc.ko" \
	"$KSRC/kernel/drivers/net/ethernet/realtek/rtl86900/sdk/src/module/ds_pkt_bcaster/dpbcaster.ko"
do
	[ -f "$gm" ] && cp -a "$gm" "$KDST/$(basename "$gm")"
done
if [ -d "$STOCK_TREE/lib/modules/features" ]; then
	mkdir -p "$R/lib/modules/features"
	cp -a "$STOCK_TREE/lib/modules/features/"*.ko "$R/lib/modules/features/" 2>/dev/null || true
fi
[ -f "$KDST/dpbcaster.ko" ] && ln -sf "$KVER/dpbcaster.ko" "$R/lib/modules/dpbcaster.ko"

# Fix 5 GHz beacon TIM IE corruption in rtk_wifi6.ko (_update_beacon DS Param assumption)
python3 "$TOPDIR/scripts/patch-wifi6.py" "$KDST/rtk_wifi6.ko"

# 2) Wi-Fi 6 PHL RF calibration tables (/etc/conf/{rtl8852ce,rtl8192xbe})
mkdir -p "$R/etc/conf"
for d in rtl8852ce rtl8192xbe; do
	[ -d "$STOCK_TREE/etc/conf/$d" ] || die "missing stock PHL RF table dir: /etc/conf/$d"
	cp -a "$STOCK_TREE/etc/conf/$d" "$R/etc/conf/$d"
done

# 3) SerDes tables (/etc/serdes) and matched signed regulatory.db pair (/lib/firmware)
#    Stock 5.10.70 enforces CONFIG_CFG80211_REQUIRE_SIGNED_REGDB=y, so regulatory.db
#    and regulatory.db.p7s MUST come as a matching signed pair from stock.
if [ -d "$STOCK_TREE/etc/serdes" ]; then
	cp -a "$STOCK_TREE/etc/serdes" "$R/etc/serdes"
fi
mkdir -p "$R/lib/firmware"
for fw in regulatory.db regulatory.db.p7s; do
	[ -f "$STOCK_TREE/lib/firmware/$fw" ] || die "missing stock signed regdb file: /lib/firmware/$fw"
	cp -af "$STOCK_TREE/lib/firmware/$fw" "$R/lib/firmware/$fw"
done

# 4) Fallback board scfg.txt & OMCI configs (used if absent on ubi_Config / /var/config)
mkdir -p "$R/etc/fx3060" "$R/config"
for cfg in scfg.txt default_scfg.txt omci_custom_opt.conf omci_ignore_mib_tbl.conf omci_mib.cfg; do
	[ -f "$STOCK_TREE/etc/$cfg" ] && cp -a "$STOCK_TREE/etc/$cfg" "$R/etc/fx3060/$cfg"
done

# 5) Standalone glibc helpers (nv, diag, iwpriv, ubiupdatevol, ubimkvol + opt-in GPON tools)
FX_BIN="$R/usr/libexec/fx3060/bin"
FX_LIB="$R/usr/libexec/fx3060/lib"
mkdir -p "$FX_BIN" "$FX_LIB"

for b in nv diag iwpriv ubiupdatevol ubimkvol omci_app omcicli pondetect rtkbosa smuxctl; do
	[ -f "$STOCK_TREE/bin/$b" ] || die "missing required stock helper: /bin/$b"
	cp -L "$STOCK_TREE/bin/$b" "$FX_BIN/$b"
	chmod 0755 "$FX_BIN/$b"
done

for lib in \
	ld-linux-aarch64.so.1 libc.so.6 libpthread.so.0 libm.so.6 libdl.so.2 librt.so.1 libgcc_s.so.1 \
	librtk.so libiw.so.29 libpr.so \
	libomci_gos.so libomci_fal.so libomci_api.so libomci_mib.so libomci_voice.so
do
	src=""
	for dir in "$STOCK_TREE/lib" "$STOCK_TREE/usr/lib"; do
		if [ -e "$dir/$lib" ]; then
			src="$dir/$lib"
			break
		fi
	done
	[ -n "$src" ] || die "missing required stock library: $lib"
	cp -L "$src" "$FX_LIB/$lib"
	chmod 0755 "$FX_LIB/$lib"
done

# Build tiny AArch64 stubs for rtkbosa's unused libmib/libgsl/libssl/libvoip imports
bash "$TOPDIR/scripts/mk-rtkbosa-stubs.sh" "$FX_LIB" "$STOCK_TREE"

# OMCI MIB entity plugins (dlopen'd from /lib/omci/ by omci_app only when GPON is enabled)
if [ -d "$STOCK_TREE/lib/omci" ]; then
	mkdir -p "$R/lib/omci"
	cp -a "$STOCK_TREE/lib/omci/"*.so "$R/lib/omci/" 2>/dev/null || true
fi

# Expose standalone helpers on standard PATH via /usr/libexec/fx3060/wrap
for tool in nv diag iwpriv omcicli rtkbosa smuxctl; do
	ln -sf ../libexec/fx3060/wrap "$R/usr/bin/$tool"
done
for tool in ubiupdatevol ubimkvol; do
	ln -sf ../libexec/fx3060/wrap "$R/usr/sbin/$tool"
done
# omci_app invokes /bin/insmod, /bin/rmmod, /bin/nv, /bin/ifconfig by absolute path
ln -sf /sbin/insmod "$R/bin/insmod"
ln -sf /sbin/rmmod "$R/bin/rmmod"
ln -sf /usr/bin/nv "$R/bin/nv"
ln -sf /sbin/ifconfig "$R/bin/ifconfig"

# Update DISTRIB_DESCRIPTION shown in LuCI System Overview
# shellcheck disable=SC1091
. "$R/etc/fx3060_release"
# shellcheck disable=SC1091
. "$R/etc/openwrt_release"
sed -i "s|^DISTRIB_DESCRIPTION=.*|DISTRIB_DESCRIPTION='${FX3060_DISTRO} ${FX3060_REVISION} Path-B (${FX3060_MODEL}) / OpenWrt ${DISTRIB_RELEASE} ${DISTRIB_REVISION}'|" \
	"$R/etc/openwrt_release"

# Install safe firstboot wrapper
if [ -f "$R/usr/libexec/fx3060/firstboot" ]; then
	mv "$R/usr/libexec/fx3060/firstboot" "$R/sbin/firstboot"
fi

# Install fw3 IPv6 REJECT->DROP wrapper (stock 5.10.70 lacks CONFIG_IP6_NF_TARGET_REJECT)
if [ -f "$R/usr/libexec/fx3060/fw3" ] && [ -x "$R/sbin/fw3" ]; then
	mv "$R/sbin/fw3" "$R/sbin/fw3.bin"
	mv "$R/usr/libexec/fx3060/fw3" "$R/sbin/fw3"
fi

# Patch LuCI Status -> Port status for ca-ne down-port speed and RTL8221B 2.5G lan1 speed
LUCI_PORTS="$R/www/luci-static/resources/view/status/include/29_ports.js"
if [ -f "$LUCI_PORTS" ]; then
	python3 "$TOPDIR/scripts/patch-luci-ports.py" "$LUCI_PORTS"
fi

# Normalize directory and executable bits (Windows git checkouts may clear +x or set 0707)
chmod 0755 "$R"
find "$R" -mindepth 1 -path "$R/tmp" -prune -o -type d -exec chmod 0755 {} +
chmod 0755 \
	"$R"/etc/board.d/01_fx3060_b1 \
	"$R"/etc/hotplug.d/iface/10-fx3060-wan-speed \
	"$R"/etc/init.d/fx3060-hw \
	"$R"/etc/init.d/fx3060-commit \
	"$R"/etc/init.d/fx3060-buttons \
	"$R"/etc/init.d/fx3060-tempmon \
	"$R"/etc/init.d/fx3060-ser \
	"$R"/etc/init.d/fx3060-gpon \
	"$R"/etc/uci-defaults/90-fx3060-defaults \
	"$R"/etc/uci-defaults/95-fx3060-gpon \
	"$R"/sbin/firstboot \
	"$R"/sbin/fw3 \
	"$R"/usr/libexec/fx3060/glibc \
	"$R"/usr/libexec/fx3060/wrap \
	"$R"/usr/libexec/fx3060/hw-init \
	"$R"/usr/libexec/fx3060/gpon-ctl \
	"$R"/usr/libexec/fx3060/factory-config.uc \
	"$R"/usr/libexec/fx3060/buttons.uc \
	"$R"/usr/libexec/fx3060/tempmon \
	"$R"/usr/libexec/fx3060/ser-watch \
	"$R"/usr/libexec/rpcd/luci.fx3060 \
	"$R"/usr/sbin/fx3060-boot 2>/dev/null || true

# Enable our init scripts in /etc/rc.d
for svc in fx3060-hw fx3060-commit fx3060-buttons fx3060-tempmon fx3060-ser fx3060-gpon; do
	start=$(sed -n 's/^START=//p' "$R/etc/init.d/$svc")
	stop=$(sed -n 's/^STOP=//p' "$R/etc/init.d/$svc")
	[ -n "$start" ] && ln -sf "../init.d/$svc" "$R/etc/rc.d/S${start}${svc}"
	[ -n "$stop" ] && ln -sf "../init.d/$svc" "$R/etc/rc.d/K${stop}${svc}"
done

rm -rf "$STOCK_TREE"

# Pack final SquashFS
out="$BUILD_DIR/rootfs.squashfs"
rm -f "$out"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -C "$TOPDIR" log -1 --format=%ct 2>/dev/null || date +%s)}"
log "creating Path B SquashFS (xz, block=${SQUASHFS_BLOCK})"
mksquashfs "$STAGE_DIR" "$out" -comp xz -b "$SQUASHFS_BLOCK" -noappend -no-xattrs \
	-mkfs-time "$SOURCE_DATE_EPOCH" -all-time "$SOURCE_DATE_EPOCH" -quiet >/dev/null

size=$(stat -c %s "$out")
free=$((ROOTFS_MAX_BYTES - size))
log "rootfs.squashfs: ${size} bytes (limit ${ROOTFS_MAX_BYTES} B, margin ${free} B)"
[ "$size" -le "$ROOTFS_MAX_BYTES" ] ||
	die "rootfs (${size} B) exceeds B1 ubi_r0/ubi_r1 limit (${ROOTFS_MAX_BYTES} B)"
