#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Pack both firmware image formats from stock dtb/kimage + assembled rootfs:
#   1) *-factory.bin     D-Link stock web UI / CLI GNU tar (fwu.sh + md5.txt)
#   2) *-sysupgrade.bin  OpenWrt NAND sysupgrade tar + fwtool metadata

set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

need tar md5sum sha256sum awk

[ -f "$BUILD_DIR/rootfs.squashfs" ] || die "missing rootfs.squashfs; run ./build.sh assemble"
[ -d "$IB_DIR" ] || die "ImageBuilder missing; run ./build.sh fetch"

BOARD="$DEVICE_TAG"
FWTOOL="$IB_DIR/staging_dir/host/bin/fwtool"
rev="r$(build_revision)"
name="${DISTRO_NAME}-${rev}-${OPENWRT_VERSION}-${BOARD}"
version="${rev}_${OPENWRT_VERSION}"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -C "$TOPDIR" log -1 --format=%ct 2>/dev/null || date +%s)}"
export SOURCE_DATE_EPOCH

mkdir -p "$BIN_DIR"
rm -f "$BIN_DIR/${DISTRO_NAME}"-*-"${BOARD}"-*.bin "$BIN_DIR/sha256sums"

# --- 1. Factory tar (D-Link stock web UI / fwu_starter.sh) -----------------
work="$BUILD_DIR/fw-factory"
rm -rf "$work"
mkdir -p "$work"

D_ID="$DEVICE_ID" \
D_MODEL="$DEVICE_MODEL" \
D_STOCK="$DEVICE_STOCK_MATCH" \
D_PHY="$DEVICE_PHY_IDS" \
D_DMAX="$DEVICE_DTB_MAX" \
D_KMAX="$DEVICE_KERNEL_MAX" \
D_RMAX="$DEVICE_ROOTFS_MAX" \
D_DVOL="$DEVICE_DATA_VOL" \
awk '
	$0 == "# @DEVICE@" {
		q = "\047"
		print "IMG_DEVICE=" q ENVIRON["D_ID"] q
		print "IMG_MODEL=" q ENVIRON["D_MODEL"] q
		print "IMG_STOCK_MATCH=" q ENVIRON["D_STOCK"] q
		print "IMG_PHY_IDS=" q ENVIRON["D_PHY"] q
		print "DTB_MAX=" ENVIRON["D_DMAX"]
		print "KERNEL_MAX=" ENVIRON["D_KMAX"]
		print "ROOTFS_MAX=" ENVIRON["D_RMAX"]
		print "DATA_VOL=" q ENVIRON["D_DVOL"] q
		next
	}
	{ print }' "$TOPDIR/firmware/fwu.sh" > "$work/fwu.sh"

grep -q "^IMG_DEVICE='${DEVICE_ID}'" "$work/fwu.sh" || die "fwu.sh device block substitution failed"
chmod 0755 "$work/fwu.sh"

KIMAGE_USE="$STOCK_DIR/kimage"
if [ "${FX3060_OC_KIMAGE:-1}" = "1" ] && command -v lzma_alone >/dev/null 2>&1; then
	KIMAGE_USE="$BUILD_DIR/kimage.oc"
	python3 "$TOPDIR/scripts/patch-kimage-oc.py" --max-size "$DEVICE_KERNEL_MAX" "$STOCK_DIR/kimage" "$KIMAGE_USE"
	python3 "$TOPDIR/scripts/patch-kimage-oc.py" --check "$KIMAGE_USE"
	log "kernel FIT (OC OPPs 1250-1300 MHz unlocked, boot default 1000 MHz): $KIMAGE_USE ($(stat -c %s "$KIMAGE_USE") bytes)"
elif [ "${FX3060_OC_KIMAGE:-1}" = "1" ]; then
	log "lzma_alone not installed; using stock kimage (install package 'lzma-alone' to unlock 1250-1300 MHz OC OPPs)"
fi

cp "$STOCK_DIR/dtb" "$work/dtb"
cp "$KIMAGE_USE" "$work/kimage"
cp "$BUILD_DIR/rootfs.squashfs" "$work/rootfs"
printf '%s_%s\n' "$DISTRO_NAME" "$version" > "$work/fwu_ver"
printf 'skip\n' > "$work/hw_ver"

# Note: stock fwu_starter.sh greps "fwu.sh" in md5.txt and diffs exact `md5sum fwu.sh` output
( cd "$work" && md5sum dtb rootfs kimage fwu_ver hw_ver fwu.sh > md5.txt )

factory="$BIN_DIR/${name}-factory.bin"
tar --format=gnu --owner=0 --group=0 --numeric-owner --mtime="@$SOURCE_DATE_EPOCH" \
	-C "$work" -cf "$factory" fwu.sh dtb rootfs kimage fwu_ver hw_ver md5.txt
log "factory image:    $factory ($(stat -c %s "$factory") bytes)"

# --- 2. OpenWrt NAND sysupgrade tar + fwtool metadata ----------------------
sysupgrade="$BIN_DIR/${name}-sysupgrade.bin"
TOPDIR="$IB_DIR" sh "$IB_DIR/scripts/sysupgrade-tar.sh" \
	--board "$BOARD" \
	--kernel "$KIMAGE_USE" \
	--rootfs "$BUILD_DIR/rootfs.squashfs" \
	--dtb "$STOCK_DIR/dtb" \
	"$sysupgrade" > "$BUILD_DIR/sysupgrade-tar.log" 2>&1 ||
	die "sysupgrade-tar.sh failed (see $BUILD_DIR/sysupgrade-tar.log)"

cat > "$BUILD_DIR/metadata.json" <<EOF
{
	"metadata_version": "1.1",
	"compat_version": "1.0",
	"supported_devices": [ "$DEVICE_BOARD" ],
	"fx3060": {
		"device": "$DEVICE_ID",
		"model": "$DEVICE_MODEL",
		"phy_ids": "$DEVICE_PHY_IDS",
		"rootfs_max": $DEVICE_ROOTFS_MAX
	},
	"version": {
		"dist": "$DISTRO_NAME",
		"version": "$version",
		"revision": "$(build_githash)",
		"target": "$OPENWRT_TARGET/$OPENWRT_SUBTARGET",
		"board": "$BOARD"
	}
}
EOF

"$FWTOOL" -I "$BUILD_DIR/metadata.json" "$sysupgrade"
"$FWTOOL" -q -i /dev/null "$sysupgrade" || die "fwtool metadata validation failed on $sysupgrade"
log "sysupgrade image: $sysupgrade ($(stat -c %s "$sysupgrade") bytes)"

( cd "$BIN_DIR" && sha256sum "$(basename "$factory")" "$(basename "$sysupgrade")" > sha256sums )
log "checksums written to $BIN_DIR/sha256sums"
