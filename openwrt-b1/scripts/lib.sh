# SPDX-License-Identifier: GPL-2.0-only
# shellcheck shell=bash
# Shared helpers for the DPN-FX3060V (B1) OpenWrt build pipeline.

TOPDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=../build.conf
. "$TOPDIR/build.conf"

DL_DIR="${DL_DIR:-$TOPDIR/dl}"
BUILD_DIR="${BUILD_DIR:-$TOPDIR/build}"
BIN_DIR="${BIN_DIR:-$TOPDIR/bin}"

DEVICE_DIR="$TOPDIR/devices/$DEVICE"
if [ ! -f "$DEVICE_DIR/device.conf" ]; then
	echo "[fx3060] unknown DEVICE '$DEVICE' (missing $DEVICE_DIR/device.conf)" >&2
	exit 1
fi
# shellcheck source=../devices/dpn-fx3060v-b1/device.conf
. "$DEVICE_DIR/device.conf"

export DEVICE_TAG IB_NAME IB_URL IB_DIR STOCK_DIR STAGE_DIR
DEVICE_TAG="$(printf '%s' "$DEVICE_BOARD" | tr ',' '_')"
: "${ROOTFS_MAX_BYTES:=$DEVICE_ROOTFS_MAX}"

IB_NAME="openwrt-imagebuilder-${OPENWRT_VERSION}-${OPENWRT_TARGET}-${OPENWRT_SUBTARGET}.Linux-x86_64"
IB_URL="${OPENWRT_MIRROR}/releases/${OPENWRT_VERSION}/targets/${OPENWRT_TARGET}/${OPENWRT_SUBTARGET}"
IB_DIR="$BUILD_DIR/$IB_NAME"

STOCK_DIR="$BUILD_DIR/stock"
STAGE_DIR="$BUILD_DIR/stage"

c_info=$'\033[1;36m'
c_warn=$'\033[1;33m'
c_err=$'\033[1;31m'
c_off=$'\033[0m'
[ -t 2 ] || { c_info=; c_warn=; c_err=; c_off=; }

log()  { printf '%s[fx3060]%s %s\n' "$c_info" "$c_off" "$*" >&2; }
warn() { printf '%s[fx3060]%s %s\n' "$c_warn" "$c_off" "$*" >&2; }
die()  { printf '%s[fx3060]%s %s\n' "$c_err" "$c_off" "$*" >&2; exit 1; }

need() {
	local t
	for t in "$@"; do
		command -v "$t" >/dev/null 2>&1 || die "missing host tool: $t"
	done
}

build_revision() {
	if [ -n "$DISTRO_REVISION" ]; then
		printf '%s\n' "$DISTRO_REVISION"
	elif git -C "$TOPDIR" rev-parse --git-dir >/dev/null 2>&1; then
		git -C "$TOPDIR" rev-list --count HEAD 2>/dev/null || echo 0
	else
		echo 0
	fi
}

build_githash() {
	git -C "$TOPDIR" rev-parse --short=8 HEAD 2>/dev/null || echo "local"
}
