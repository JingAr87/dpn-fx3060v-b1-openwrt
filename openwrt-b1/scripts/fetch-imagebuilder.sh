#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Fetch and SHA256-verify the OpenWrt armsr/armv8 ImageBuilder.

set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

need curl tar zstd sha256sum

mkdir -p "$DL_DIR" "$BUILD_DIR"

tarball="${IB_NAME}.tar.zst"
sums="sha256sums.${OPENWRT_VERSION}"

if [ ! -f "$DL_DIR/$sums" ]; then
	log "fetching $IB_URL/sha256sums"
	curl -fsSL "$IB_URL/sha256sums" -o "$DL_DIR/$sums.part"
	mv "$DL_DIR/$sums.part" "$DL_DIR/$sums"
fi

if [ ! -f "$DL_DIR/$tarball" ]; then
	log "downloading $tarball"
	curl -fL --progress-bar "$IB_URL/$tarball" -o "$DL_DIR/$tarball.part"
	mv "$DL_DIR/$tarball.part" "$DL_DIR/$tarball"
fi

log "verifying $tarball checksum"
( cd "$DL_DIR" && grep -F "$tarball" "$sums" | sha256sum -c --quiet ) ||
	die "SHA256 mismatch for $DL_DIR/$tarball"

if [ ! -d "$IB_DIR" ]; then
	log "extracting $tarball -> $BUILD_DIR"
	tar --zstd -xf "$DL_DIR/$tarball" -C "$BUILD_DIR"
fi

[ -f "$IB_DIR/Makefile" ] || die "ImageBuilder extraction incomplete: $IB_DIR"
log "ImageBuilder ready: $IB_DIR"
