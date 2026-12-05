# SPDX-License-Identifier: GPL-2.0-only
# OpenWrt NAND A/B sysupgrade platform hooks for D-Link DPN-FX3060V (B1).
# Replaces armsr EFI/GPT disk upgrade logic with dual-bank UBI flashing.

REQUIRE_IMAGE_METADATA=1

# Stage glibc shim + UBI/nv helpers into stage2 RAM_ROOT so same-bank in-place
# upgrades (when the other bank preserves stock firmware) can flash from RAM
# after /rom and /overlay are unmounted.
RAMFS_COPY_BIN="jsonfilter"
RAMFS_COPY_DATA="/etc/fx3060_release /usr/libexec/fx3060/glibc /usr/libexec/fx3060/bin/nv /usr/libexec/fx3060/bin/ubiupdatevol /usr/libexec/fx3060/lib/ld-linux-aarch64.so.1 /usr/libexec/fx3060/lib/libc.so.6 /usr/libexec/fx3060/lib/libpthread.so.0"

fx3060_is_stock_version() {
	case "$1" in
		DPN-FX3060V_*) return 0 ;;
		*) return 1 ;;
	esac
}

fx3060_choose_target() {
	local cur="$1" other other_ver
	other=$((1 - cur))
	other_ver=$(fx3060_nv_run getenv "sw_version${other}" 2>/dev/null | sed -n "s/^sw_version${other}=//p")
	if fx3060_is_stock_version "$other_ver"; then
		if [ "${FORCE:-0}" = "1" ] && [ -f /tmp/fx3060_overwrite_stock ]; then
			echo "$other"
		else
			echo "$cur"
		fi
	else
		echo "$other"
	fi
}

fx3060_running_bank() {
	case " $(cat "${FX3060_CMDLINE:-/proc/cmdline}" 2>/dev/null) " in
		*" root=31:8 "*)  echo 0 ;;
		*" root=31:11 "*) echo 1 ;;
		*) echo "" ;;
	esac
}

fx3060_vol_dev() {
	local d sys_ubi="${FX3060_SYS_UBI:-/sys/class/ubi}"
	for d in "$sys_ubi"/ubi0_*; do
		[ -f "$d/name" ] || continue
		if [ "$(cat "$d/name" 2>/dev/null)" = "$1" ]; then
			echo "/dev/${d##*/}"
			return 0
		fi
	done
	return 1
}

fx3060_vol_bytes() {
	cat "${FX3060_SYS_UBI:-/sys/class/ubi}/${1#/dev/}/data_bytes" 2>/dev/null
}

fx3060_tar_size() {
	tar -tvf "$1" "$2" 2>/dev/null | awk '{ print $3; exit }'
}

fx3060_tar_fdt_magic() {
	local hdr
	hdr=$(tar -xOf "$1" "$2" 2>/dev/null | head -c 4 | hexdump -n 4 -v -e '1/1 "%02x"' 2>/dev/null)
	[ "$hdr" = "d00dfeed" ]
}

fx3060_nv_run() {
	local nv_cmd="${FX3060_NV_CMD:-}"
	if [ -n "$nv_cmd" ]; then
		$nv_cmd "$@"
	else
		mkdir -p /var/run 2>/dev/null || true
		/usr/libexec/fx3060/glibc /usr/libexec/fx3060/bin/nv "$@"
	fi
}

fx3060_live_phy_ids() {
	local diag_cmd="${FX3060_DIAG_CMD:-/usr/bin/diag}"
	local p=0 r out=""
	[ -x "$diag_cmd" ] || return 0
	while [ "$p" -le 6 ]; do
		r=$(
			for reg in 2 3; do
				"$diag_cmd" rt_port get phy-reg port "$p" page 0 register "$reg" 2>/dev/null
			done | sed -n 's/.*Register [23]: 0x\([0-9A-Fa-f][0-9A-Fa-f]*\).*/\1/p' | tr -d '\n' | tr 'A-F' 'a-f'
		)
		[ "${#r}" -eq 8 ] || return 0
		out="$out${out:+ }$r"
		p=$((p + 1))
	done
	echo "$out"
}

platform_check_image() {
	local img="$1"
	local cur target board_dir k_sz r_sz d_sz dev_k dev_r dev_d lim_k lim_r lim_d other_ver
	local meta="/tmp/.fx3060_meta.json" want_phy live_phy
	local fwtool_cmd="${FX3060_FWTOOL_CMD:-fwtool}"
	local jsonfilter_cmd="${FX3060_JSONFILTER_CMD:-jsonfilter}"

	[ -r /etc/fx3060_release ] && . /etc/fx3060_release

	cur=$(fx3060_running_bank)
	[ -n "$cur" ] || { echo "Cannot detect running bank from /proc/cmdline" >&2; return 1; }
	target=$(fx3060_choose_target "$cur")
	if [ "$target" = "$cur" ]; then
		other_ver=$(fx3060_nv_run getenv "sw_version$((1 - cur))" 2>/dev/null | sed -n "s/^sw_version$((1 - cur))=//p")
		echo "fx3060: preserving stock firmware in bank $((1 - cur)) ($other_ver); upgrading bank $target in-place from RAM" >&2
	fi

	if command -v "$fwtool_cmd" >/dev/null 2>&1 && command -v "$jsonfilter_cmd" >/dev/null 2>&1; then
		"$fwtool_cmd" -q -i "$meta" "$img" || { rm -f "$meta"; echo "Invalid or missing fwtool metadata" >&2; return 74; }
		want_phy=$("$jsonfilter_cmd" -i "$meta" -e '@.fx3060.phy_ids' 2>/dev/null || true)
		rm -f "$meta"
		if [ -n "$want_phy" ] && [ "${FORCE:-0}" != "1" ] && [ ! -f /tmp/fx3060_force ]; then
			live_phy=$(fx3060_live_phy_ids)
			if [ -n "$live_phy" ] && [ "$live_phy" != "$want_phy" ]; then
				echo "Hardware PHY ID mismatch (image='$want_phy', live='$live_phy'); pass -F to override" >&2
				return 1
			fi
		fi
	fi

	# Structural checks return 74 (notify_firmware_broken -> forceable=0 in validate_firmware_image)
	board_dir=$(tar -tf "$img" 2>/dev/null | grep -m1 '/CONTROL$' | sed 's|/CONTROL$||')
	[ -n "$board_dir" ] || { echo "Not a valid OpenWrt sysupgrade tar" >&2; return 74; }

	dev_d=$(fx3060_vol_dev "ubi_DTB${target}") || { echo "Missing ubi_DTB${target}" >&2; return 74; }
	dev_k=$(fx3060_vol_dev "ubi_k${target}")   || { echo "Missing ubi_k${target}" >&2; return 74; }
	dev_r=$(fx3060_vol_dev "ubi_r${target}")   || { echo "Missing ubi_r${target}" >&2; return 74; }

	d_sz=$(fx3060_tar_size "$img" "${board_dir}/dtb")
	k_sz=$(fx3060_tar_size "$img" "${board_dir}/kernel")
	r_sz=$(fx3060_tar_size "$img" "${board_dir}/root")

	lim_d=$(fx3060_vol_bytes "$dev_d")
	lim_k=$(fx3060_vol_bytes "$dev_k")
	lim_r=$(fx3060_vol_bytes "$dev_r")

	[ -n "$d_sz" ] && [ -n "$lim_d" ] && [ "$d_sz" -gt 0 ] && [ "$d_sz" -le "$lim_d" ] || { echo "DTB size invalid ($d_sz / $lim_d)" >&2; return 74; }
	[ -n "$k_sz" ] && [ -n "$lim_k" ] && [ "$k_sz" -gt 0 ] && [ "$k_sz" -le "$lim_k" ] || { echo "Kernel size invalid ($k_sz / $lim_k)" >&2; return 74; }
	[ -n "$r_sz" ] && [ -n "$lim_r" ] && [ "$r_sz" -gt 0 ] && [ "$r_sz" -le "$lim_r" ] || { echo "Rootfs size invalid ($r_sz / $lim_r)" >&2; return 74; }

	fx3060_tar_fdt_magic "$img" "${board_dir}/dtb" || { echo "DTB in sysupgrade tar has invalid FDT magic" >&2; return 74; }
	fx3060_tar_fdt_magic "$img" "${board_dir}/kernel" || { echo "Kernel in sysupgrade tar has invalid FIT magic" >&2; return 74; }
	[ "$(tar -xOf "$img" "${board_dir}/root" 2>/dev/null | head -c 4)" = "hsqs" ] || {
		echo "Rootfs in sysupgrade tar is not SquashFS" >&2
		return 74
	}

	return 0
}

fx3060_flash_bank() {
	local img="$1" cur="$2" target="$3"
	local other=$((1 - cur))
	local board_dir dev_d dev_k dev_r d_sz k_sz r_sz lim_d lim_k lim_r new_ver dist ver
	local ubi_cmd="${FX3060_UBIUPDATEVOL_CMD:-/usr/libexec/fx3060/glibc /usr/libexec/fx3060/bin/ubiupdatevol}"
	local fwtool_cmd="${FX3060_FWTOOL_CMD:-fwtool}"
	local jsonfilter_cmd="${FX3060_JSONFILTER_CMD:-jsonfilter}"
	local meta="/tmp/.fx3060_meta.json"

	[ -r /etc/fx3060_release ] && . /etc/fx3060_release

	board_dir=$(tar -tf "$img" 2>/dev/null | grep -m1 '/CONTROL$' | sed 's|/CONTROL$||')
	if [ -z "$board_dir" ]; then
		echo "fx3060: refusing non-sysupgrade image; target bank $target untouched" >&2
		return 1
	fi
	dev_d=$(fx3060_vol_dev "ubi_DTB${target}") || return 1
	dev_k=$(fx3060_vol_dev "ubi_k${target}")   || return 1
	dev_r=$(fx3060_vol_dev "ubi_r${target}")   || return 1

	d_sz=$(fx3060_tar_size "$img" "${board_dir}/dtb")
	k_sz=$(fx3060_tar_size "$img" "${board_dir}/kernel")
	r_sz=$(fx3060_tar_size "$img" "${board_dir}/root")
	lim_d=$(fx3060_vol_bytes "$dev_d")
	lim_k=$(fx3060_vol_bytes "$dev_k")
	lim_r=$(fx3060_vol_bytes "$dev_r")

	# Validate sizes before touching flash so a bad image never clears sw_valid on an untouched bank
	if [ -z "$d_sz" ] || [ -z "$k_sz" ] || [ -z "$r_sz" ] || \
	   [ -z "$lim_d" ] || [ -z "$lim_k" ] || [ -z "$lim_r" ] || \
	   [ "$d_sz" -le 0 ] || [ "$d_sz" -gt "$lim_d" ] || \
	   [ "$k_sz" -le 0 ] || [ "$k_sz" -gt "$lim_k" ] || \
	   [ "$r_sz" -le 0 ] || [ "$r_sz" -gt "$lim_r" ]; then
		echo "fx3060: invalid image member sizes; target bank $target untouched" >&2
		return 1
	fi

	# For same-bank in-place upgrades, switch committed fallback to the untouched
	# other bank BEFORE writing a single byte so power loss mid-flash auto-recovers
	# into Stock on the other bank.
	if [ "$target" = "$cur" ]; then
		fx3060_nv_run setenv sw_commit "$other" >/dev/null 2>&1 || true
		fx3060_nv_run setenv sw_active "$other" >/dev/null 2>&1 || true
		fx3060_nv_run setenv sw_tryactive 2 >/dev/null 2>&1 || true
		fx3060_nv_run setenv "sw_valid${target}" 0 >/dev/null 2>&1 || true
	fi

	# Stream directly into UBI volumes without extra staging copies
	if ! tar -xOf "$img" "${board_dir}/dtb" | $ubi_cmd "$dev_d" -s "$d_sz" - || \
	   ! tar -xOf "$img" "${board_dir}/kernel" | $ubi_cmd "$dev_k" -s "$k_sz" - || \
	   ! tar -xOf "$img" "${board_dir}/root" | $ubi_cmd "$dev_r" -s "$r_sz" -; then
		fx3060_nv_run setenv "sw_valid${target}" 0 >/dev/null 2>&1 || true
		return 1
	fi

	# Record the NEW image version from fwtool metadata (never the old running version)
	new_ver=""
	if command -v "$fwtool_cmd" >/dev/null 2>&1 && command -v "$jsonfilter_cmd" >/dev/null 2>&1; then
		if "$fwtool_cmd" -q -i "$meta" "$img" 2>/dev/null; then
			dist=$("$jsonfilter_cmd" -i "$meta" -e '@.version.dist' 2>/dev/null || true)
			ver=$("$jsonfilter_cmd" -i "$meta" -e '@.version.version' 2>/dev/null || true)
			[ -n "$dist" ] && [ -n "$ver" ] && new_ver="${dist}_${ver}"
			rm -f "$meta"
		fi
	fi
	[ -n "$new_ver" ] || new_ver="${FX3060_DISTRO:-OpenWrt-FX3060V}_sysupgrade"

	fx3060_nv_run setenv "sw_version${target}" "$new_ver" >/dev/null 2>&1 || true
	fx3060_nv_run setenv "sw_valid${target}" 1 >/dev/null 2>&1 || true
	fx3060_nv_run setenv sw_updater openwrt >/dev/null 2>&1 || true
	fx3060_nv_run setenv sw_tryactive "$target" >/dev/null 2>&1 || true
	return 0
}

platform_pre_upgrade() {
	local img="$1"
	local cur target mnt vol
	local overlay_dir="${FX3060_OVERLAY_DIR:-/overlay}"
	local mounts_file="${FX3060_MOUNTS_FILE:-/proc/mounts}"
	local ok_flag="${FX3060_UPGRADE_OK:-/tmp/.fx3060_upgrade_ok}"
	local same_flag="${FX3060_SAMEBANK_FLAG:-/tmp/.fx3060_samebank_target}"

	rm -f "$ok_flag" "$same_flag"
	[ -r /etc/fx3060_release ] && . /etc/fx3060_release
	vol="${FX3060_DATA_VOL:-rootfs_data}"

	cur=$(fx3060_running_bank)
	[ -n "$cur" ] || return 1
	target=$(fx3060_choose_target "$cur")

	if [ "$target" != "$cur" ]; then
		fx3060_flash_bank "$img" "$cur" "$target" || return 1
	else
		# Defer same-bank flashing until stage2 RAM_ROOT when /rom is unmounted
		printf '%s %s\n' "$cur" "$target" > "$same_flag"
	fi

	# Stage overlay wipe + optional kept configuration backup while /overlay is mounted.
	# Linux 5.10 UBIFS forbids double-mounting an active UBI volume (EBUSY), so write
	# directly to /overlay when it is already mounted as ubifs.
	if grep -q " ${overlay_dir} ubifs " "$mounts_file" 2>/dev/null; then
		touch "${overlay_dir}/.fx3060_wipe"
		if [ -n "${UPGRADE_BACKUP:-}" ] && [ -f "$UPGRADE_BACKUP" ]; then
			cp -f "$UPGRADE_BACKUP" "${overlay_dir}/.fx3060_keep.tgz"
		else
			rm -f "${overlay_dir}/.fx3060_keep.tgz"
		fi
		sync
	elif fx3060_vol_dev "$vol" >/dev/null 2>&1; then
		mnt="/tmp/.fx3060_data_upg"
		mkdir -p "$mnt"
		if mount -t ubifs "ubi0:${vol}" "$mnt" 2>/dev/null; then
			touch "$mnt/.fx3060_wipe"
			if [ -n "${UPGRADE_BACKUP:-}" ] && [ -f "$UPGRADE_BACKUP" ]; then
				cp -f "$UPGRADE_BACKUP" "$mnt/.fx3060_keep.tgz"
			else
				rm -f "$mnt/.fx3060_keep.tgz"
			fi
			sync
			umount "$mnt" 2>/dev/null || true
		fi
		rmdir "$mnt" 2>/dev/null || true
	fi

	[ "$target" != "$cur" ] && touch "$ok_flag"
	return 0
}

platform_do_upgrade() {
	local img="$1"
	local ok_flag="${FX3060_UPGRADE_OK:-/tmp/.fx3060_upgrade_ok}"
	local same_flag="${FX3060_SAMEBANK_FLAG:-/tmp/.fx3060_samebank_target}"
	local cur target

	if [ -f "$same_flag" ]; then
		read -r cur target < "$same_flag"
		rm -f "$same_flag"
		# Release any lazy-mounted old rootfs/overlay before opening active ubi_r*
		umount /mnt/rom 2>/dev/null || true
		umount /mnt/overlay 2>/dev/null || true
		umount /mnt 2>/dev/null || true
		sync
		if fx3060_flash_bank "$img" "$cur" "$target"; then
			touch "$ok_flag"
			echo "fx3060: bank $target updated in-place from RAM (stock bank $((1 - cur)) untouched); rebooting to trial boot"
		else
			echo "fx3060: in-place upgrade of bank $target FAILED; rebooting safely into stock bank $((1 - cur))" >&2
		fi
		return 0
	fi

	if [ -f "$ok_flag" ]; then
		echo "fx3060: new firmware written to inactive bank; rebooting to trial boot"
	else
		echo "fx3060: upgrade FAILED; rebooting into untouched running bank" >&2
	fi
	# Let /lib/upgrade/do_stage2 perform clean umount -a && reboot -f
	return 0
}

platform_copy_config() {
	return 0
}
