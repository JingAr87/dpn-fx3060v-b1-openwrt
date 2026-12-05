#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Extract stock dtb, kimage, rootfs, and fwu_ver from EITHER:
#   1) A D-Link stock firmware .bin tar (STOCK_FW or ./stock/*.bin), OR
#   2) A verified live flash dump directory (STOCK_DUMP_DIR containing
#      backups/ubi0_2_k0.bin, backups/ubi0_3_r0.bin, extracted/ubi0_1_DTB0.bin).

set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

need tar md5sum python3 unsquashfs

stock_tar_version() { tar -xOf "$1" fwu_ver 2>/dev/null | head -n 1; }

extract_from_tar() {
	local fw="$1"
	log "extracting stock firmware tarball: $fw"
	rm -rf "$STOCK_DIR"
	mkdir -p "$STOCK_DIR"
	tar -xf "$fw" -C "$STOCK_DIR"

	local m
	for m in dtb kimage rootfs md5.txt; do
		[ -f "$STOCK_DIR/$m" ] || die "member '$m' missing in $fw"
	done

	( cd "$STOCK_DIR" && grep -E ' (dtb|kimage|rootfs)$' md5.txt | md5sum -c --quiet ) ||
		die "md5 mismatch in stock firmware $fw"
	basename "$fw" > "$STOCK_DIR/.source"
}

extract_from_dump() {
	local root="$1"
	local k_in="$root/backups/ubi0_2_k0.bin"
	local r_in="$root/backups/ubi0_3_r0.bin"
	local d_in="$root/extracted/ubi0_1_DTB0.bin"

	[ -f "$k_in" ] || die "missing kernel dump: $k_in"
	[ -f "$r_in" ] || die "missing rootfs dump: $r_in"
	[ -f "$d_in" ] || die "missing DTB dump: $d_in"

	log "extracting stock kernel/dtb/rootfs from verified dump: $root"
	rm -rf "$STOCK_DIR"
	mkdir -p "$STOCK_DIR"

	# Trim FDT (dtb), FIT (kimage), and SquashFS (rootfs) to their exact header sizes.
	python3 - "$d_in" "$STOCK_DIR/dtb" "$k_in" "$STOCK_DIR/kimage" "$r_in" "$STOCK_DIR/rootfs" <<'PY'
import struct, sys

def trim_fdt(src, dst, label):
    data = open(src, "rb").read()
    magic, totalsize = struct.unpack(">II", data[:8])
    if magic != 0xd00dfeed:
        sys.exit(f"{label}: bad FDT/FIT magic {hex(magic)}")
    if totalsize == 0 or totalsize > len(data):
        sys.exit(f"{label}: invalid totalsize {totalsize} > {len(data)}")
    open(dst, "wb").write(data[:totalsize])
    print(f"[fx3060] trimmed {label}: {totalsize} bytes")

def trim_squashfs(src, dst):
    data = open(src, "rb").read()
    if data[:4] != b"hsqs":
        sys.exit("rootfs: missing SquashFS magic 'hsqs'")
    # SquashFS 4.0 superblock bytes_used is uint64 LE at offset 40; padded to 4 KiB
    bytes_used, = struct.unpack("<Q", data[40:48])
    padded = (bytes_used + 4095) & ~4095
    if padded == 0 or padded > len(data):
        sys.exit(f"rootfs: invalid SquashFS bytes_used {bytes_used} (padded {padded} > {len(data)})")
    open(dst, "wb").write(data[:padded])
    print(f"[fx3060] trimmed rootfs: {padded} bytes (superblock bytes_used={bytes_used})")

trim_fdt(sys.argv[1], sys.argv[2], "dtb")
trim_fdt(sys.argv[3], sys.argv[4], "kimage")
trim_squashfs(sys.argv[5], sys.argv[6])
PY

	# Extract /etc/version directly from the stock SquashFS as fwu_ver
	local tmpv="$STOCK_DIR/.ver_extract"
	rm -rf "$tmpv"
	unsquashfs -q -n -d "$tmpv" "$STOCK_DIR/rootfs" etc/version >/dev/null
	[ -f "$tmpv/etc/version" ] || die "etc/version missing inside stock rootfs"
	cp "$tmpv/etc/version" "$STOCK_DIR/fwu_ver"
	rm -rf "$tmpv"
	printf 'dump:%s\n' "$root" > "$STOCK_DIR/.source"
}

fw="$STOCK_FW"
if [ -z "$fw" ] && [ -z "$STOCK_DUMP_DIR" ]; then
	for f in "$TOPDIR"/stock/*.bin; do
		[ -f "$f" ] || continue
		if stock_tar_version "$f" | grep -Eq "$DEVICE_STOCK_MATCH"; then
			fw="$f"
			break
		fi
	done
fi

if [ -n "$fw" ]; then
	[ -f "$fw" ] || die "STOCK_FW not found: $fw"
	extract_from_tar "$fw"
elif [ -n "$STOCK_DUMP_DIR" ]; then
	[ -d "$STOCK_DUMP_DIR" ] || die "STOCK_DUMP_DIR not found: $STOCK_DUMP_DIR"
	extract_from_dump "$STOCK_DUMP_DIR"
else
	die "no stock firmware source: set STOCK_FW=<path.bin> or STOCK_DUMP_DIR=<backup-dir>"
fi

[ "$(head -c 4 "$STOCK_DIR/rootfs")" = "hsqs" ] || die "stock rootfs is not SquashFS"

ver=$(head -n 1 "$STOCK_DIR/fwu_ver" 2>/dev/null || true)
log "stock version: ${ver:-unknown}"
printf '%s\n' "$ver" | grep -Eq "$DEVICE_STOCK_MATCH" ||
	die "stock firmware '$ver' does not match $DEVICE_MODEL ($DEVICE_STOCK_MATCH)"

dtb_sz=$(stat -c %s "$STOCK_DIR/dtb")
k_sz=$(stat -c %s "$STOCK_DIR/kimage")
[ "$dtb_sz" -le "$DEVICE_DTB_MAX" ] || die "dtb ($dtb_sz B) exceeds DEVICE_DTB_MAX ($DEVICE_DTB_MAX B)"
[ "$k_sz" -le "$DEVICE_KERNEL_MAX" ] || die "kimage ($k_sz B) exceeds DEVICE_KERNEL_MAX ($DEVICE_KERNEL_MAX B)"
log "stock components verified: dtb=${dtb_sz}B, kimage=${k_sz}B"
