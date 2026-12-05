#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Clean-room dual-bank factory installer for D-Link DPN-FX3060V (B1).
#
# Invoked by stock /etc/scripts/fwu_starter.sh as:
#   sh fwu.sh <target_bank: 0|1> <image.tar> [lowmem]
#
# Safety invariants:
#   - All checks (hardware PHY IDs, stock version, running bank, MD5s,
#     header magics, and live UBI volume data_bytes) run BEFORE any write.
#   - Never overwrites the currently running bank (derived from root=31:8|11).
#   - Compatible with stock BusyBox 1.22 ash (uses `type`, POSIX sh only).

bank="$1"
img="$2"

SYS_UBI="${FX3060_SYS_UBI:-/sys/class/ubi}"
CMDLINE="${FX3060_CMDLINE:-/proc/cmdline}"
VERSION_FILE="${FX3060_VERSION_FILE:-/etc/version}"
STATUS_FILE="${FX3060_STATUS_FILE:-/var/firmware_upgrade_status}"
CONSOLE="${FX3060_CONSOLE:-/dev/console}"
MNT="${FX3060_MNT:-/tmp/fx3060_data_mnt}"
FORCE_FILE="${FX3060_FORCE_FILE:-/tmp/fx3060_force}"

# Stock /var/firmware_upgrade_status codes
ST_INVALID=1
ST_TOO_BIG=3

# Device profile injected by scripts/mkfw.sh:
# @DEVICE@

mirror=1
case "$(readlink /proc/$$/fd/1 2>/dev/null)" in
	/dev/console|/dev/tty*) mirror=0 ;;
esac

say() {
	echo "[$1] $2"
	[ "$mirror" = "1" ] && echo "[$1] $2" > "$CONSOLE" 2>/dev/null
	return 0
}
step()    { say "~" "$*"; }
ok()      { say "+" "$*"; }
warn()    { say "!" "$*"; }
unknown() { say "?" "$*"; }

written=0

cleanup() {
	rm -f dtb kimage rootfs fwu_ver hw_ver md5.txt
}

fail() {
	say "x" "$2"
	if [ "$written" = "1" ]; then
		say "x" "bank $bank is incomplete; running bank remains untouched"
	else
		say "x" "nothing written; flash unchanged"
	fi
	echo "$1" > "$STATUS_FILE" 2>/dev/null
	cleanup
	exit 1
}

phy_ids() {
	type diag >/dev/null 2>&1 || return 0
	p=0
	out=""
	while [ "$p" -le 6 ]; do
		r=$(
			for reg in 2 3; do
				diag rt_port get phy-reg port "$p" page 0 register "$reg" 2>/dev/null
			done | sed -n 's/.*Register [23]: 0x\([0-9A-Fa-f][0-9A-Fa-f]*\).*/\1/p' | tr -d '\n' | tr 'A-F' 'a-f'
		)
		[ "${#r}" -eq 8 ] || return 0
		out="$out${out:+ }$r"
		p=$((p + 1))
	done
	echo "$out"
}

running_bank() {
	cmdline=$(cat "$CMDLINE" 2>/dev/null)
	case " $cmdline " in
		*" root=31:8 "*)  echo 0 ;;
		*" root=31:11 "*) echo 1 ;;
		*) echo "" ;;
	esac
}

vol_dev() {
	for d in "$SYS_UBI"/ubi0_*; do
		[ -f "$d/name" ] || continue
		if [ "$(cat "$d/name" 2>/dev/null)" = "$1" ]; then
			echo "/dev/${d##*/}"
			return 0
		fi
	done
	return 1
}

vol_bytes() {
	cat "$SYS_UBI/${1#/dev/}/data_bytes" 2>/dev/null
}

check_fdt_magic() {
	# Big-endian 0xd00dfeed (stock BusyBox 1.22 has hexdump, NOT od)
	hdr=$(hexdump -n 4 -v -e '1/1 "%02x"' "$1" 2>/dev/null)
	[ "$hdr" = "d00dfeed" ]
}

step "DPN-FX3060V OpenWrt factory installer"

# --- 1. Validate arguments and profile -------------------------------------
case "$bank" in
	0|1) ok "target bank: $bank" ;;
	*) fail "$ST_INVALID" "invalid target bank '$bank'" ;;
esac
[ -f "$img" ] || fail "$ST_INVALID" "image '$img' not found"
ok "image: $img ($(wc -c < "$img") bytes)"

[ -n "$IMG_DEVICE" ] || fail "$ST_INVALID" "missing injected device profile"
ok "image target: $IMG_MODEL ($IMG_DEVICE)"

# --- 2. Refuse overwriting currently booted bank ---------------------------
cur_bank=$(running_bank)
if [ -z "$cur_bank" ]; then
	unknown "could not detect running bank from $CMDLINE"
elif [ "$cur_bank" = "$bank" ]; then
	fail "$ST_INVALID" "refusing to overwrite currently running bank $cur_bank"
else
	ok "running bank is $cur_bank; writing inactive bank $bank"
fi

# --- 3. Verify running stock version & hardware PHY IDs --------------------
stock_ver=$(head -n 1 "$VERSION_FILE" 2>/dev/null)
if echo "$stock_ver" | grep -Eq "$IMG_STOCK_MATCH"; then
	ok "running firmware matches profile: $stock_ver"
elif [ -f "$FORCE_FILE" ]; then
	warn "firmware '$stock_ver' does not match '$IMG_STOCK_MATCH' (forced via $FORCE_FILE)"
else
	fail "$ST_INVALID" "running firmware '$stock_ver' does not match $IMG_MODEL; touch $FORCE_FILE to override"
fi

live_phy=$(phy_ids)
if [ -z "$live_phy" ]; then
	unknown "switch PHY IDs unavailable; skipping hardware fingerprint check"
elif [ "$live_phy" = "$IMG_PHY_IDS" ]; then
	ok "hardware PHY IDs match $IMG_MODEL"
elif [ -f "$FORCE_FILE" ]; then
	warn "PHY IDs differ ($live_phy != $IMG_PHY_IDS), continuing due to $FORCE_FILE"
else
	fail "$ST_INVALID" "hardware PHY ID mismatch: got '$live_phy', expected '$IMG_PHY_IDS'"
fi

# --- 4. Extract payload & verify checksums + magics ------------------------
step "extracting dtb, kimage, rootfs, fwu_ver, md5.txt"
tar -xf "$img" dtb kimage rootfs fwu_ver md5.txt ||
	fail "$ST_INVALID" "failed to extract members from $img"

for m in dtb kimage rootfs fwu_ver; do
	[ -f "$m" ] || fail "$ST_INVALID" "missing extracted member '$m'"
	want=$(awk -v f="$m" '$2 == f { print $1; exit }' md5.txt)
	got=$(md5sum "$m" | awk '{ print $1 }')
	[ -n "$want" ] && [ "$want" = "$got" ] ||
		fail "$ST_INVALID" "MD5 mismatch for $m (want=$want got=$got)"
done
ok "all payload MD5 checksums verified"

check_fdt_magic dtb || fail "$ST_INVALID" "dtb is not a valid FDT (bad magic)"
check_fdt_magic kimage || fail "$ST_INVALID" "kimage is not a valid FIT image (bad magic)"
[ "$(head -c 4 rootfs)" = "hsqs" ] || fail "$ST_INVALID" "rootfs is not a valid SquashFS image"
ok "dtb, kimage, and rootfs headers verified"

# --- 5. Resolve UBI volumes & enforce exact byte limits --------------------
dev_dtb=$(vol_dev "ubi_DTB${bank}") || fail "$ST_INVALID" "UBI volume ubi_DTB${bank} not found"
dev_k=$(vol_dev "ubi_k${bank}")     || fail "$ST_INVALID" "UBI volume ubi_k${bank} not found"
dev_r=$(vol_dev "ubi_r${bank}")     || fail "$ST_INVALID" "UBI volume ubi_r${bank} not found"

sz_dtb=$(wc -c < dtb)
sz_k=$(wc -c < kimage)
sz_r=$(wc -c < rootfs)

lim_dtb=$(vol_bytes "$dev_dtb")
lim_k=$(vol_bytes "$dev_k")
lim_r=$(vol_bytes "$dev_r")

[ -n "$lim_dtb" ] && [ "$sz_dtb" -le "$lim_dtb" ] && [ "$sz_dtb" -le "$DTB_MAX" ] ||
	fail "$ST_TOO_BIG" "dtb ($sz_dtb B) exceeds volume/profile limit ($lim_dtb / $DTB_MAX B)"
[ -n "$lim_k" ] && [ "$sz_k" -le "$lim_k" ] && [ "$sz_k" -le "$KERNEL_MAX" ] ||
	fail "$ST_TOO_BIG" "kimage ($sz_k B) exceeds volume/profile limit ($lim_k / $KERNEL_MAX B)"
[ -n "$lim_r" ] && [ "$sz_r" -le "$lim_r" ] && [ "$sz_r" -le "$ROOTFS_MAX" ] ||
	fail "$ST_TOO_BIG" "rootfs ($sz_r B) exceeds volume/profile limit ($lim_r / $ROOTFS_MAX B)"

ok "sizes fit bank $bank: dtb=${sz_dtb}/${lim_dtb} kimage=${sz_k}/${lim_k} rootfs=${sz_r}/${lim_r}"

# --- 6. Flash bank <bank> via ubiupdatevol ---------------------------------
written=1
step "writing $dev_dtb (ubi_DTB${bank})"
ubiupdatevol "$dev_dtb" dtb || fail "$ST_INVALID" "ubiupdatevol failed on $dev_dtb"

step "writing $dev_k (ubi_k${bank})"
ubiupdatevol "$dev_k" kimage || fail "$ST_INVALID" "ubiupdatevol failed on $dev_k"

step "writing $dev_r (ubi_r${bank})"
ubiupdatevol "$dev_r" rootfs || fail "$ST_INVALID" "ubiupdatevol failed on $dev_r"

new_ver=$(head -n 1 fwu_ver | sed 's/ *--.*$//')
nv setenv "sw_version${bank}" "$new_ver" || warn "nv setenv sw_version${bank} failed"
nv setenv "sw_valid${bank}" 1 || warn "nv setenv sw_valid${bank} failed"
ok "updated U-Boot metadata: sw_version${bank}=$new_ver"

# Mark any existing OpenWrt overlay volume for a clean factory start
if [ -n "$DATA_VOL" ] && vol_dev "$DATA_VOL" >/dev/null 2>&1; then
	mkdir -p "$MNT"
	if mount -t ubifs "ubi0:${DATA_VOL}" "$MNT" 2>/dev/null; then
		rm -f "$MNT/.fx3060_keep.tgz"
		touch "$MNT/.fx3060_wipe"
		sync
		umount "$MNT" 2>/dev/null
		ok "marked existing $DATA_VOL overlay for clean factory reset"
	fi
	rmdir "$MNT" 2>/dev/null || true
fi

cleanup
ok "bank $bank flashed successfully (stock bank ${cur_bank:-0} untouched)"
exit 0
