#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Build the OpenWrt 25.12 armsr/armv8 userland rootfs tarball via ImageBuilder.

set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

need make sed awk

[ -d "$IB_DIR" ] || die "ImageBuilder missing; run ./build.sh fetch"

overlay="$BUILD_DIR/files"
rm -rf "$overlay"
mkdir -p "$overlay"

cp -a "$TOPDIR/files/." "$overlay/"

# Normalize overlay permissions (avoid leaking Windows/host 0707 perms into ImageBuilder)
find "$overlay" -type d -exec chmod 0755 {} +
find "$overlay" -type f -exec chmod 0644 {} +
chmod 0755 \
	"$overlay"/etc/board.d/01_fx3060_b1 \
	"$overlay"/etc/init.d/fx3060-hw \
	"$overlay"/etc/init.d/fx3060-commit \
	"$overlay"/etc/uci-defaults/90-fx3060-defaults \
	"$overlay"/usr/libexec/fx3060/* \
	"$overlay"/usr/sbin/fx3060-boot 2>/dev/null || true

# Bake device and release metadata into /etc/fx3060_release
rev=$(build_revision)
mkdir -p "$overlay/etc"
cat > "$overlay/etc/fx3060_release" <<EOF
FX3060_DISTRO='$DISTRO_NAME'
FX3060_PROFILE='path-b'
FX3060_REVISION='r$rev'
FX3060_GITHASH='$(build_githash)'
FX3060_OPENWRT='$OPENWRT_VERSION'
FX3060_BUILD_DATE='$(date -u +%Y-%m-%dT%H:%M:%SZ)'
FX3060_DEVICE='$DEVICE_ID'
FX3060_BOARD='$DEVICE_BOARD'
FX3060_MODEL='$DEVICE_MODEL'
FX3060_STOCK_MATCH='$DEVICE_STOCK_MATCH'
FX3060_PHY_IDS='$DEVICE_PHY_IDS'
FX3060_LAN_PORTS='$DEVICE_LAN_PORTS'
FX3060_DTB_MAX='$DEVICE_DTB_MAX'
FX3060_KERNEL_MAX='$DEVICE_KERNEL_MAX'
FX3060_ROOTFS_MAX='$DEVICE_ROOTFS_MAX'
FX3060_DATA_VOL='$DEVICE_DATA_VOL'
FX3060_DATA_ID='$DEVICE_DATA_ID'
FX3060_DATA_MAX_MB='$DEVICE_DATA_MAX_MB'
FX3060_DATA_RESERVE_PEBS='$DEVICE_DATA_RESERVE_PEBS'
EOF

# Build package list: armsr defaults minus all kmod-* and removed packages, plus ours
ib_info=$(make -s -C "$IB_DIR" info)
defaults=$(sed -n 's/^Default Packages: //p' <<<"$ib_info")
profile_pkgs=$(awk '/^generic:/{f=1;next} f && /Packages:/{sub(/.*Packages: /,""); print; exit}' <<<"$ib_info")

pkgs=""
for p in $defaults $profile_pkgs; do
	case "$p" in
		kmod-*) pkgs="$pkgs -$p"; continue ;;
	esac
	for r in $OPENWRT_PKGS_REMOVE; do
		if [ "$p" = "$r" ]; then
			pkgs="$pkgs -$p"
			continue 2
		fi
	done
done
for p in $OPENWRT_PKGS_ADD; do
	pkgs="$pkgs $p"
done

log "ImageBuilder packages:$pkgs"

rm -rf "$BUILD_DIR/ib-out"
make -C "$IB_DIR" image \
	PROFILE=generic \
	PACKAGES="$pkgs" \
	FILES="$overlay" \
	EXTRA_IMAGE_NAME=fx3060b1 \
	BIN_DIR="$BUILD_DIR/ib-out"

tgz=$(find "$BUILD_DIR/ib-out" -maxdepth 1 -name '*fx3060b1*rootfs.tar.gz' | head -n 1)
[ -n "$tgz" ] && [ -f "$tgz" ] || die "ImageBuilder did not produce rootfs.tar.gz"

cp "$tgz" "$BUILD_DIR/openwrt-rootfs.tar.gz"
manifest=$(find "$BUILD_DIR/ib-out" -maxdepth 1 -name '*.manifest' | head -n 1 || true)
[ -n "$manifest" ] && cp "$manifest" "$BUILD_DIR/openwrt.manifest"
log "OpenWrt rootfs tarball ready: $BUILD_DIR/openwrt-rootfs.tar.gz ($(stat -c %s "$BUILD_DIR/openwrt-rootfs.tar.gz") B)"
