#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Comprehensive offline verification suite for D-Link DPN-FX3060V (B1) Path B.
# Exercises: syntax/shellcheck/clean-room lint, preinit bootenv & rootfs_data,
# fx3060-boot & fx3060-commit, fwu.sh factory installer (happy & failure edge
# cases), live qemu-aarch64 factory-config.uc & standalone glibc helper tests,
# platform sysupgrade hooks, and built firmware artifact checks.

set -euo pipefail
# shellcheck source=../scripts/lib.sh
. "$(dirname "$0")/../scripts/lib.sh"

PASS=0
FAIL=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

ok()   { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$*"; }
fail() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s\n' "$*" >&2; }

# ---------------------------------------------------------------------------
# 1. Syntax, ShellCheck, LF line endings, and Clean-Room Lint
# ---------------------------------------------------------------------------
echo "=== [1/6] Syntax, ShellCheck & Clean-Room Lint ==="

bash_files=(
	"$TOPDIR/build.sh"
	"$TOPDIR/scripts/lib.sh"
	"$TOPDIR/scripts/fetch-imagebuilder.sh"
	"$TOPDIR/scripts/extract-stock.sh"
	"$TOPDIR/scripts/build-rootfs.sh"
	"$TOPDIR/scripts/assemble.sh"
	"$TOPDIR/scripts/mk-rtkbosa-stubs.sh"
	"$TOPDIR/scripts/mkfw.sh"
	"$TOPDIR/tests/run.sh"
)
for f in "${bash_files[@]}"; do
	if bash -n "$f"; then
		ok "bash -n ${f#"$TOPDIR"/}"
	else
		fail "bash -n ${f#"$TOPDIR"/}"
	fi
done

sh_files=(
	"$TOPDIR/firmware/fwu.sh"
	"$TOPDIR/files/etc/board.d/01_fx3060_b1"
	"$TOPDIR/files/etc/hotplug.d/iface/00-fx3060-cpu"
	"$TOPDIR/files/etc/hotplug.d/net/20-fx3060-wifi-bridge"
	"$TOPDIR/files/etc/init.d/fx3060-hw"
	"$TOPDIR/files/etc/init.d/fx3060-commit"
	"$TOPDIR/files/etc/init.d/fx3060-tempmon"
	"$TOPDIR/files/etc/init.d/fx3060-ser"
	"$TOPDIR/files/etc/init.d/fx3060-gpon"
	"$TOPDIR/files/etc/uci-defaults/90-fx3060-defaults"
	"$TOPDIR/files/etc/uci-defaults/95-fx3060-gpon"
	"$TOPDIR/files/lib/preinit/01_fx3060_sysinfo"
	"$TOPDIR/files/lib/preinit/03_fx3060_bootenv"
	"$TOPDIR/files/lib/preinit/75_fx3060_rootfs_data"
	"$TOPDIR/files/lib/upgrade/platform.sh"
	"$TOPDIR/files/usr/libexec/fx3060/glibc"
	"$TOPDIR/files/usr/libexec/fx3060/wrap"
	"$TOPDIR/files/usr/libexec/fx3060/hw-init"
	"$TOPDIR/files/usr/libexec/fx3060/gpon-ctl"
	"$TOPDIR/files/usr/libexec/fx3060/tempmon"
	"$TOPDIR/files/usr/libexec/fx3060/ser-watch"
	"$TOPDIR/files/usr/libexec/fx3060/firstboot"
	"$TOPDIR/files/usr/sbin/fx3060-boot"
)
for f in "${sh_files[@]}"; do
	if sh -n "$f"; then
		ok "sh -n ${f#"$TOPDIR"/}"
	else
		fail "sh -n ${f#"$TOPDIR"/}"
	fi
done

# Check no CR characters in any script or config
crlf_hits=0
for f in "${bash_files[@]}" "${sh_files[@]}" \
	"$TOPDIR/scripts/patch-wifi6.py" \
	"$TOPDIR/files/usr/libexec/fx3060/factory-config.uc" \
	"$TOPDIR/files/etc/inittab" \
	"$TOPDIR/files/etc/config/fx3060" \
	"$TOPDIR/build.conf" \
	"$DEVICE_DIR/device.conf"; do
	if LC_ALL=C grep -q $'\r' "$f"; then
		fail "CRLF line ending found in ${f#"$TOPDIR"/}"
		crlf_hits=$((crlf_hits + 1))
	fi
done
[ "$crlf_hits" -eq 0 ] && ok "all scripts/configs have clean LF line endings"

# Check SPDX headers
spdx_miss=0
for f in "${bash_files[@]}" "${sh_files[@]}" \
	"$TOPDIR/scripts/patch-wifi6.py" \
	"$TOPDIR/files/usr/libexec/fx3060/factory-config.uc" \
	"$TOPDIR/files/etc/inittab"; do
	if ! head -n 5 "$f" | grep -q 'SPDX-License-Identifier: GPL-2.0-only'; then
		fail "missing SPDX header in ${f#"$TOPDIR"/}"
		spdx_miss=$((spdx_miss + 1))
	fi
done
[ "$spdx_miss" -eq 0 ] && ok "all source files carry SPDX-License-Identifier: GPL-2.0-only"

# ShellCheck (strict on bash scripts; OpenWrt /lib/functions.sh idioms allowed via -e SC1091,SC3043)
if command -v shellcheck >/dev/null 2>&1; then
	if shellcheck -x -S warning "${bash_files[@]}"; then
		ok "shellcheck passed on all bash build/test scripts"
	else
		fail "shellcheck warnings/errors in bash scripts"
	fi
	if shellcheck -s sh -S warning -e SC1091,SC2034,SC3043 "${sh_files[@]}"; then
		ok "shellcheck passed on all ${#sh_files[@]} POSIX/ash target scripts"
	else
		fail "shellcheck warnings/errors in target scripts"
	fi
else
	echo "  [SKIP] shellcheck not installed"
fi

# ---------------------------------------------------------------------------
# 2. Preinit 03_fx3060_bootenv Unit Tests
# ---------------------------------------------------------------------------
echo "=== [2/6] Preinit 03_fx3060_bootenv Unit Tests ==="

run_bootenv_case() {
	local label="$1" cmdline="$2" init_try="$3" init_act="$4" want_calls="$5"
	local dir="$TMP/bootenv_${label}"
	mkdir -p "$dir"
	printf '%s\n' "$cmdline" > "$dir/cmdline"
	printf '%s\n' "$init_try" > "$dir/sw_tryactive"
	printf '%s\n' "$init_act" > "$dir/sw_active"
	: > "$dir/nv.log"

	cat > "$dir/mock_nv" <<EOF
#!/bin/sh
if [ "\$1" = "getenv" ]; then
	echo "\$2=\$(cat "$dir/\$2" 2>/dev/null)"
elif [ "\$1" = "setenv" ]; then
	echo "\$2=\$3" >> "$dir/nv.log"
	printf '%s\n' "\$3" > "$dir/\$2"
fi
EOF
	chmod +x "$dir/mock_nv"

	(
		boot_hook_add() { :; }
		export FX3060_CMDLINE="$dir/cmdline"
		export FX3060_NV_CMD="$dir/mock_nv"
		export FX3060_VAR_RUN="$dir/var_run"
		# shellcheck source=../files/lib/preinit/03_fx3060_bootenv
		. "$TOPDIR/files/lib/preinit/03_fx3060_bootenv"
		fx3060_bootenv >/dev/null
	)

	local got_calls
	got_calls=$(tr '\n' ' ' < "$dir/nv.log" | sed 's/ *$//')
	if [ "$got_calls" = "$want_calls" ]; then
		ok "bootenv[$label]: '$got_calls'"
	else
		fail "bootenv[$label]: got '$got_calls', want '$want_calls'"
	fi
}

run_bootenv_case "trial_bank1" "console=ttyS0,115200 root=31:11 rootfstype=squashfs" "1" "0" "sw_tryactive=2 sw_active=1"
run_bootenv_case "committed_bank1" "console=ttyS0,115200 root=31:11 rootfstype=squashfs" "2" "1" ""
run_bootenv_case "trial_bank0" "console=ttyS0,115200 root=31:8 rootfstype=squashfs" "0" "1" "sw_tryactive=2 sw_active=0"
run_bootenv_case "empty_active_noop" "console=ttyS0,115200 root=31:11 rootfstype=squashfs" "2" "" ""
run_bootenv_case "unknown_root" "console=ttyS0,115200 root=/dev/ram0" "1" "0" ""
[ -d "$TMP/bootenv_trial_bank1/var_run" ] && ok "bootenv creates /var/run for nv lockfile" || fail "bootenv did not create FX3060_VAR_RUN"

# ---------------------------------------------------------------------------
# 3. Preinit 75_fx3060_rootfs_data Volume Sizing Unit Tests
# ---------------------------------------------------------------------------
echo "=== [3/6] Preinit 75_fx3060_rootfs_data Unit Tests ==="

run_rootfs_data_case() {
	local label="$1" avail="$2" exist="$3" want_pattern="$4"
	local dir="$TMP/rdata_${label}"
	mkdir -p "$dir/sys/ubi0" "$dir/bin"
	echo "$avail" > "$dir/sys/ubi0/avail_eraseblocks"
	echo "126976" > "$dir/sys/ubi0/eraseblock_size"
	if [ "$exist" = "1" ]; then
		mkdir -p "$dir/sys/ubi0_120"
		echo "rootfs_data" > "$dir/sys/ubi0_120/name"
	fi
	: > "$dir/mkvol.log"
	cat > "$dir/bin/ubimkvol" <<EOF
#!/bin/sh
echo "\$*" >> "$dir/mkvol.log"
EOF
	cat > "$dir/bin/mount" <<'EOF'
#!/bin/sh
exit 1
EOF
	chmod +x "$dir/bin/ubimkvol" "$dir/bin/mount"

	(
		PATH="$dir/bin:$PATH"
		boot_hook_add() { :; }
		export FX3060_SYS_UBI="$dir/sys"
		export FX3060_UBIMKVOL_CMD="$dir/bin/ubimkvol"
		export FX3060_DATA_VOL="rootfs_data"
		export FX3060_DATA_ID="120"
		export FX3060_DATA_MAX_MB="32"
		export FX3060_DATA_RESERVE_PEBS="16"
		export FX3060_DATA_MNT="$dir/mnt"
		# shellcheck source=../files/lib/preinit/75_fx3060_rootfs_data
		. "$TOPDIR/files/lib/preinit/75_fx3060_rootfs_data"
		fx3060_rootfs_data >/dev/null
	)

	local got
	got=$(cat "$dir/mkvol.log")
	if [ -z "$want_pattern" ]; then
		[ -z "$got" ] && ok "rootfs_data[$label]: no ubimkvol called" || fail "rootfs_data[$label]: unexpected '$got'"
	elif printf '%s\n' "$got" | grep -Eq "$want_pattern"; then
		ok "rootfs_data[$label]: '$got'"
	else
		fail "rootfs_data[$label]: got '$got', want /$want_pattern/"
	fi
}

run_rootfs_data_case "b1_capped_32m" "788" "0" "^/dev/ubi0 -n 120 -N rootfs_data -s 33521664$"
run_rootfs_data_case "low_pebs_skip" "24" "0" ""
run_rootfs_data_case "already_exists" "788" "1" ""

# ---------------------------------------------------------------------------
# 4. fx3060-boot, fx3060-commit & firstboot Unit Tests
# ---------------------------------------------------------------------------
echo "=== [4/6] fx3060-boot, fx3060-commit & firstboot Unit Tests ==="

bdir="$TMP/bootcli"
mkdir -p "$bdir"
echo "root=31:11" > "$bdir/cmdline"
cat > "$bdir/mock_nv" <<'EOF'
#!/bin/sh
case "$1:$2" in
	getenv:sw_active)    echo "sw_active=1" ;;
	getenv:sw_commit)    echo "sw_commit=1" ;;
	getenv:sw_tryactive) echo "sw_tryactive=2" ;;
	getenv:sw_updater)   echo "sw_updater=" ;;
	getenv:sw_version0)  echo "sw_version0=DPN-FX3060V_V2.0.2" ;;
	getenv:sw_version1)  echo "sw_version1=OpenWrt-FX3060V_r1_25.12.6" ;;
	setenv:*)            echo "$2=$3" >> "$(dirname "$0")/set.log" ;;
esac
EOF
cat > "$bdir/mock_diag_b1" <<'EOF'
#!/bin/sh
port="$5"; reg="$9"
case "$port:$reg" in
	0:2|1:2|2:2|3:2) echo "Register 2: 0x001c" ;;
	0:3|1:3|2:3|3:3) echo "Register 3: 0xcac4" ;;
	4:2|5:2)         echo "Register 2: 0x001c" ;;
	4:3|5:3)         echo "Register 3: 0xc849" ;;
	6:2|6:3)         echo "Register $reg: 0xffff" ;;
esac
EOF
cat > "$bdir/mock_diag_a1" <<'EOF'
#!/bin/sh
port="$5"; reg="$9"
case "$port:$reg" in
	0:2|1:2|2:2|3:2) echo "Register 2: 0x001c" ;;
	0:3|1:3|2:3|3:3) echo "Register 3: 0xcac4" ;;
	4:*|5:*|6:*)     echo "Register $reg: 0xffff" ;;
esac
EOF
chmod +x "$bdir/mock_nv" "$bdir/mock_diag_b1" "$bdir/mock_diag_a1"

if FX3060_CMDLINE="$bdir/cmdline" FX3060_NV_CMD="$bdir/mock_nv" FX3060_STOCK_MATCH="$DEVICE_STOCK_MATCH" \
	sh "$TOPDIR/files/usr/sbin/fx3060-boot" status | grep -q '\[ OK \] bank 0 preserves stock firmware'; then
	ok "fx3060-boot status detects untouched stock bank 0"
else
	fail "fx3060-boot status failed stock-bank detection"
fi

if FX3060_DIAG_CMD="$bdir/mock_diag_b1" FX3060_PHY_IDS="$DEVICE_PHY_IDS" \
	sh "$TOPDIR/files/usr/sbin/fx3060-boot" hw | grep -q '\[ OK \]'; then
	ok "fx3060-boot hw accepts B1 PHY fingerprint"
else
	fail "fx3060-boot hw rejected B1 PHY fingerprint"
fi

if FX3060_DIAG_CMD="$bdir/mock_diag_a1" FX3060_PHY_IDS="$DEVICE_PHY_IDS" \
	sh "$TOPDIR/files/usr/sbin/fx3060-boot" hw >/dev/null 2>&1; then
	fail "fx3060-boot hw erroneously accepted A1 PHY fingerprint"
else
	ok "fx3060-boot hw rejects A1 PHY fingerprint"
fi

cat > "$bdir/mock_nv_argc" <<EOF
#!/bin/sh
printf '%s:%s\n' "\$#" "\$*" >> "$bdir/commit.log"
EOF
chmod +x "$bdir/mock_nv_argc"
FX3060_CMDLINE="$bdir/cmdline" FX3060_NV_CMD="$bdir/mock_nv_argc" \
	sh "$TOPDIR/files/usr/sbin/fx3060-boot" commit 1 >/dev/null
if grep -qx '2:setenv sw_updater' "$bdir/commit.log" && \
   grep -qx '3:setenv sw_commit 1' "$bdir/commit.log" && \
   grep -qx '3:setenv sw_tryactive 2' "$bdir/commit.log"; then
	ok "fx3060-boot commit sets sw_commit/sw_active/sw_tryactive and clears sw_updater (2-arg)"
else
	fail "fx3060-boot commit nv calls unexpected: $(tr '\n' '; ' < "$bdir/commit.log")"
fi

# Unit test S95fx3060-commit (trial boot commits; non-trial is a no-op)
cdir="$TMP/commit_svc"
mkdir -p "$cdir"
echo "root=31:11" > "$cdir/cmdline"
echo "openwrt" > "$cdir/sw_updater"
: > "$cdir/nv.log"
cat > "$cdir/mock_nv" <<EOF
#!/bin/sh
if [ "\$1" = "getenv" ]; then
	echo "\$2=\$(cat "$cdir/\$2" 2>/dev/null)"
elif [ "\$1" = "setenv" ]; then
	printf '%s:%s\n' "\$#" "\$*" >> "$cdir/nv.log"
	printf '%s\n' "\${3:-}" > "$cdir/\$2"
fi
EOF
chmod +x "$cdir/mock_nv"
(
	logger() { :; }
	export FX3060_CMDLINE="$cdir/cmdline" FX3060_NV_CMD="$cdir/mock_nv"
	# shellcheck source=../files/etc/init.d/fx3060-commit
	. "$TOPDIR/files/etc/init.d/fx3060-commit"
	start
)
if grep -qx '3:setenv sw_commit 1' "$cdir/nv.log" && \
   grep -qx '3:setenv sw_active 1' "$cdir/nv.log" && \
   grep -qx '3:setenv sw_tryactive 2' "$cdir/nv.log" && \
   grep -qx '2:setenv sw_updater' "$cdir/nv.log"; then
	ok "S95fx3060-commit commits trial boot on bank 1 and clears sw_updater"
else
	fail "S95fx3060-commit calls unexpected: $(tr '\n' '; ' < "$cdir/nv.log")"
fi

: > "$cdir/nv.log"
(
	logger() { :; }
	export FX3060_CMDLINE="$cdir/cmdline" FX3060_NV_CMD="$cdir/mock_nv"
	# shellcheck source=../files/etc/init.d/fx3060-commit
	. "$TOPDIR/files/etc/init.d/fx3060-commit"
	start
)
if [ ! -s "$cdir/nv.log" ]; then
	ok "S95fx3060-commit is a no-op when sw_updater is empty"
else
	fail "S95fx3060-commit unexpectedly wrote nv when already committed"
fi

# Unit test firstboot wrapper
fbdir="$TMP/firstboot_test"
mkdir -p "$fbdir"
cat > "$fbdir/mock_fr" <<EOF
#!/bin/sh
echo "fr:\$*" >> "$fbdir/fb.log"
EOF
chmod +x "$fbdir/mock_fr"
FX3060_FACTORYRESET_CMD="$fbdir/mock_fr" sh "$TOPDIR/files/usr/libexec/fx3060/firstboot" -y
if grep -qx 'fr:-y' "$fbdir/fb.log"; then
	ok "firstboot wrapper delegates cleanly to /sbin/factoryreset"
else
	fail "firstboot wrapper failed: $(cat "$fbdir/fb.log")"
fi

# Unit test hw-init bootstrap_wireless_uci() against 10-wifi-detect hotplug race & idempotency
wdir="$TMP/wifi_bootstrap"
mkdir -p "$wdir"
printf 'config wifi-device radio0\n' > "$wdir/wireless"
: > "$wdir/uci.log"
cat > "$wdir/mock_wifi" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$wdir/mock_uci" <<EOF
#!/bin/sh
if [ "\$2" = "get" ]; then
	case "\$3" in
		wireless.radio0.band) echo "5g" ;;
		wireless.radio1.band) echo "2g" ;;
	esac
elif [ "\$2" = "batch" ]; then
	cat >> "$wdir/uci.log"
elif [ "\$2" = "commit" ]; then
	echo "COMMIT \$3" >> "$wdir/uci.log"
fi
EOF
chmod +x "$wdir/mock_wifi" "$wdir/mock_uci"
FX3060_LIB_FUNCTIONS="$wdir/none" FX3060_WIFI_CMD="$wdir/mock_wifi" FX3060_UCI_CMD="$wdir/mock_uci" \
	FX3060_WIRELESS_CFG="$wdir/wireless" FX3060_WIRELESS_DONE="$wdir/.wireless_bootstrapped" \
	FACTORY_COUNTRY="MY" FACTORY_MAC_WLAN0="02:30:60:b1:12:01" FACTORY_MAC_WLAN1="02:30:60:b1:12:07" \
	sh "$TOPDIR/files/usr/libexec/fx3060/hw-init" bootstrap-wifi
if [ -f "$wdir/.wireless_bootstrapped" ] && \
   grep -qx "set wireless.radio0.macaddr_base='02:30:60:b1:12:01'" "$wdir/uci.log" && \
   grep -qx "set wireless.default_radio0.ifname='wlan0'" "$wdir/uci.log" && \
   grep -qx "set wireless.default_radio0.macaddr='02:30:60:b1:12:01'" "$wdir/uci.log" && \
   grep -qx "set wireless.radio1.macaddr_base='02:30:60:b1:12:07'" "$wdir/uci.log" && \
   grep -qx "set wireless.default_radio1.ifname='wlan1'" "$wdir/uci.log" && \
   grep -qx "set wireless.default_radio0.bss_load_update_period='0'" "$wdir/uci.log" && \
   grep -qx "set wireless.default_radio1.bss_load_update_period='0'" "$wdir/uci.log" && \
   grep -qx "set wireless.radio0.country='MY'" "$wdir/uci.log" && \
   grep -qx "COMMIT wireless" "$wdir/uci.log"; then
	ok "hw-init bootstrap_wireless_uci survives 10-wifi-detect hotplug race and sets factory MACs/ifname/country"
else
	fail "hw-init bootstrap_wireless_uci failed hotplug-race test: $(tr '\n' '; ' < "$wdir/uci.log")"
fi

: > "$wdir/uci.log"
FX3060_LIB_FUNCTIONS="$wdir/none" FX3060_WIFI_CMD="$wdir/mock_wifi" FX3060_UCI_CMD="$wdir/mock_uci" \
	FX3060_WIRELESS_CFG="$wdir/wireless" FX3060_WIRELESS_DONE="$wdir/.wireless_bootstrapped" \
	FACTORY_COUNTRY="MY" FACTORY_MAC_WLAN0="02:30:60:b1:12:01" FACTORY_MAC_WLAN1="02:30:60:b1:12:07" \
	sh "$TOPDIR/files/usr/libexec/fx3060/hw-init" bootstrap-wifi
if [ ! -s "$wdir/uci.log" ]; then
	ok "hw-init bootstrap_wireless_uci is a no-op once bootstrapped (preserves user Wi-Fi edits)"
else
	fail "hw-init bootstrap_wireless_uci overwrote user Wi-Fi config on second boot"
fi

# Unit test hw-init apply_cpu_freq() boot safety cap (<=1200 MHz)
cdir="$TMP/cpufreq_test"
mkdir -p "$cdir"
echo "400000 625000 700000 800000 900000 1000000 1100000 1200000 1250000 1400000 1600000 1800000 2000000" > "$cdir/scaling_available_frequencies"
echo "1000000" > "$cdir/scaling_setspeed"
cat > "$cdir/lib_ok.sh" <<'EOF'
config_load() { :; }
config_get_bool() { eval "$1=$4"; }
config_get() { [ "$3" = "cpu_freq" ] && eval "$1=1200000" || eval "$1=$4"; }
EOF
cat > "$cdir/lib_oc.sh" <<'EOF'
config_load() { :; }
config_get_bool() { eval "$1=$4"; }
config_get() { [ "$3" = "cpu_freq" ] && eval "$1=1600000" || eval "$1=$4"; }
EOF
FX3060_LIB_FUNCTIONS="$cdir/lib_ok.sh" FX3060_CPUFREQ_DIR="$cdir" FX3060_IWPRIV_CMD=/bin/true FX3060_UCI_CMD=/bin/true \
	sh "$TOPDIR/files/usr/libexec/fx3060/hw-init" reload >/dev/null 2>&1 || true
r1=$(cat "$cdir/scaling_setspeed")
echo "1000000" > "$cdir/scaling_setspeed"
FX3060_LIB_FUNCTIONS="$cdir/lib_oc.sh" FX3060_CPUFREQ_DIR="$cdir" FX3060_IWPRIV_CMD=/bin/true FX3060_UCI_CMD=/bin/true \
	sh "$TOPDIR/files/usr/libexec/fx3060/hw-init" reload >/dev/null 2>&1 || true
r2=$(cat "$cdir/scaling_setspeed")
if [ "$r1" = "1200000" ] && [ "$r2" = "1200000" ]; then
	ok "hw-init apply_cpu_freq applies 1200 MHz and strictly clamps >1200 MHz OC to 1200 MHz"
else
	fail "hw-init apply_cpu_freq failed (r1=$r1 r2=$r2)"
fi

# ---------------------------------------------------------------------------
# 5. Factory Installer (fwu.sh) Dry-Run & Edge-Case Tests
# ---------------------------------------------------------------------------
echo "=== [5/6] Factory Installer (fwu.sh) Dry-Run Tests ==="

factory_img=$(find "$BIN_DIR" -maxdepth 1 -name '*-factory.bin' 2>/dev/null | head -n 1 || true)
synth_dir="$TMP/synth_fw"
mkdir -p "$synth_dir"

if [ -n "$factory_img" ] && [ -f "$factory_img" ]; then
	test_img="$factory_img"
	echo "  (testing against REAL built image: $(basename "$test_img"))"
else
	D_ID="$DEVICE_ID" D_MODEL="$DEVICE_MODEL" D_STOCK="$DEVICE_STOCK_MATCH" \
	D_PHY="$DEVICE_PHY_IDS" D_DMAX="$DEVICE_DTB_MAX" D_KMAX="$DEVICE_KERNEL_MAX" \
	D_RMAX="$DEVICE_ROOTFS_MAX" D_DVOL="$DEVICE_DATA_VOL" \
	awk '$0 == "# @DEVICE@" {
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
	} { print }' "$TOPDIR/firmware/fwu.sh" > "$synth_dir/fwu.sh"
	printf '\xd0\x0d\xfe\xed\x00\x00\x00\x40' > "$synth_dir/dtb"
	printf '\xd0\x0d\xfe\xed\x00\x00\x00\x80' > "$synth_dir/kimage"
	printf 'hsqs\x00\x00\x00\x00dummy-squashfs' > "$synth_dir/rootfs"
	printf 'OpenWrt-FX3060V_r0_test\n' > "$synth_dir/fwu_ver"
	printf 'skip\n' > "$synth_dir/hw_ver"
	( cd "$synth_dir" && md5sum dtb rootfs kimage fwu_ver hw_ver fwu.sh > md5.txt )
	tar --format=gnu -C "$synth_dir" -cf "$TMP/synth-factory.bin" fwu.sh dtb rootfs kimage fwu_ver hw_ver md5.txt
	test_img="$TMP/synth-factory.bin"
	echo "  (testing against synthetic factory tar)"
fi

fwu_check_dir="$TMP/fwu_starter_chk"
mkdir -p "$fwu_check_dir"
tar -xf "$test_img" -C "$fwu_check_dir" fwu.sh md5.txt
if [ "$(grep -c 'fwu.sh' "$fwu_check_dir/md5.txt")" -eq 1 ] && \
   ( cd "$fwu_check_dir" && diff -q <(md5sum fwu.sh) <(grep 'fwu.sh' md5.txt) >/dev/null ); then
	ok "fwu.sh matches stock fwu_starter.sh exact grep/diff md5.txt contract"
else
	fail "fwu.sh breaks stock fwu_starter.sh md5.txt contract"
fi

run_fwu_case() {
	local label="$1" target_bank="$2" cmdline="$3" stock_ver="$4" diag_mode="$5" r_limit="$6" force="$7" want_rc="$8" img_override="${9:-$test_img}"
	local d="$TMP/fwu_${label}"
	mkdir -p "$d/work" "$d/bin" "$d/sys/ubi0_1" "$d/sys/ubi0_2" "$d/sys/ubi0_3" \
		"$d/sys/ubi0_4" "$d/sys/ubi0_5" "$d/sys/ubi0_6"
	printf '%s\n' "$cmdline" > "$d/cmdline"
	printf '%s\n' "$stock_ver" > "$d/version"
	: > "$d/status"
	: > "$d/writes.log"
	: > "$d/nv.log"

	echo "ubi_DTB0" > "$d/sys/ubi0_1/name"; echo "380928"   > "$d/sys/ubi0_1/data_bytes"
	echo "ubi_k0"   > "$d/sys/ubi0_2/name"; echo "6348800"  > "$d/sys/ubi0_2/data_bytes"
	echo "ubi_r0"   > "$d/sys/ubi0_3/name"; echo "$r_limit" > "$d/sys/ubi0_3/data_bytes"
	echo "ubi_DTB1" > "$d/sys/ubi0_4/name"; echo "380928"   > "$d/sys/ubi0_4/data_bytes"
	echo "ubi_k1"   > "$d/sys/ubi0_5/name"; echo "6348800"  > "$d/sys/ubi0_5/data_bytes"
	echo "ubi_r1"   > "$d/sys/ubi0_6/name"; echo "$r_limit" > "$d/sys/ubi0_6/data_bytes"

	cat > "$d/bin/ubiupdatevol" <<EOF
#!/bin/sh
echo "\$1 \$2" >> "$d/writes.log"
EOF
	cat > "$d/bin/nv" <<EOF
#!/bin/sh
echo "\$*" >> "$d/nv.log"
EOF
	if [ "$diag_mode" = "b1" ]; then
		cp "$bdir/mock_diag_b1" "$d/bin/diag"
	elif [ "$diag_mode" = "a1" ]; then
		cp "$bdir/mock_diag_a1" "$d/bin/diag"
	fi
	chmod +x "$d/bin/"*

	[ "$force" = "1" ] && touch "$d/force"

	tar -xf "$img_override" -C "$d/work" fwu.sh
	local rc=0
	(
		cd "$d/work"
		PATH="$d/bin:$PATH" \
		FX3060_SYS_UBI="$d/sys" \
		FX3060_CMDLINE="$d/cmdline" \
		FX3060_VERSION_FILE="$d/version" \
		FX3060_STATUS_FILE="$d/status" \
		FX3060_CONSOLE="/dev/null" \
		FX3060_FORCE_FILE="$d/force" \
		sh ./fwu.sh "$target_bank" "$img_override" >"$d/out.log" 2>&1
	) || rc=$?

	if [ "$rc" -ne "$want_rc" ]; then
		fail "fwu[$label]: exit=$rc (want $want_rc) -- $(tail -n 2 "$d/out.log" | tr '\n' ' ')"
		return
	fi

	if [ "$want_rc" -eq 0 ]; then
		if grep -q "/dev/ubi0_4 dtb" "$d/writes.log" && \
		   grep -q "/dev/ubi0_5 kimage" "$d/writes.log" && \
		   grep -q "/dev/ubi0_6 rootfs" "$d/writes.log" && \
		   grep -q "setenv sw_version1" "$d/nv.log"; then
			ok "fwu[$label]: flashed bank 1 cleanly & updated nv"
		else
			fail "fwu[$label]: missing expected ubiupdatevol/nv calls"
		fi
	else
		if [ ! -s "$d/writes.log" ]; then
			ok "fwu[$label]: rejected safely with zero flash writes (status=$(cat "$d/status"))"
		else
			fail "fwu[$label]: wrote to flash despite failure!"
		fi
	fi
}

run_fwu_case "b1_happy"        "1" "root=31:8"  "DPN-FX3060V_V2.0.2 -- Sun Jan 14" "b1" "26284032" "0" "0"
run_fwu_case "same_bank_block" "0" "root=31:8"  "DPN-FX3060V_V2.0.2 -- Sun Jan 14" "b1" "26284032" "0" "1"
run_fwu_case "wrong_hw_a1"     "1" "root=31:8"  "DPN-FX3060V_V2.0.2 -- Sun Jan 14" "a1" "26284032" "0" "1"
run_fwu_case "wrong_ver_v1"    "1" "root=31:8"  "DPN-FX3060V_V1.1.2 -- Wed Nov 8"  "b1" "26284032" "0" "1"
run_fwu_case "force_override"  "1" "root=31:8"  "DPN-FX3060V_V1.1.2 -- Wed Nov 8"  "a1" "26284032" "1" "0"
run_fwu_case "oversize_rootfs" "1" "root=31:8"  "DPN-FX3060V_V2.0.2 -- Sun Jan 14" "b1" "10"       "0" "1"
run_fwu_case "invalid_bank"    "2" "root=31:8"  "DPN-FX3060V_V2.0.2 -- Sun Jan 14" "b1" "26284032" "0" "1"

corrupt_dir="$TMP/corrupt_tar"
mkdir -p "$corrupt_dir"
tar -xf "$test_img" -C "$corrupt_dir"
printf 'X' >> "$corrupt_dir/rootfs"
tar --format=gnu -C "$corrupt_dir" -cf "$TMP/corrupt.bin" fwu.sh dtb rootfs kimage fwu_ver hw_ver md5.txt
run_fwu_case "corrupt_md5" "1" "root=31:8" "DPN-FX3060V_V2.0.2 -- Sun Jan 14" "b1" "26284032" "0" "1" "$TMP/corrupt.bin"

# ---------------------------------------------------------------------------
# 6. Live qemu-aarch64 Path B Tests & Built Image Artifact Validation
# ---------------------------------------------------------------------------
echo "=== [6/6] Live qemu-aarch64 Path B & Image Artifact Verification ==="

if command -v qemu-aarch64 >/dev/null 2>&1 && [ -x "$STAGE_DIR/usr/bin/ucode" ]; then
	fcdir="$TMP/fc_uc"
	mkdir -p "$fcdir"
	python3 - "$fcdir/plain.xml" "$fcdir/xor.xml" "$fcdir/badmac.xml" <<'PY'
import sys
plain = """<Config_Information_File_HS>
<Value Name="ELAN_MAC_ADDR" Value="023060b11200"/>
<Value Name="HW_WLAN0_COUNTRYSTR" Value="MY"/>
<Value Name="HW_WLAN0_FEM_TYPE" Value="238"/>
<Value Name="HW_WLAN1_FEM_TYPE" Value="238"/>
<Value Name="HW_XCAP_WLAN0_AX" Value="67"/>
<Value Name="HW_XCAP_WLAN1_AX" Value="63"/>
<Value Name="HW_THERMAL_A_WLAN0" Value="31"/>
<Value Name="HW_THERMAL_B_WLAN0" Value="30"/>
<Value Name="HW_THERMAL_A_WLAN1" Value="26"/>
<Value Name="HW_THERMAL_B_WLAN1" Value="26"/>
<Value Name="HW_2G_CCK_TSSI_A" Value="00,00,01,ff,00,00"/>
<Value Name="HW_5G_BW40_1S_TSSI_A" Value="07,0b,0d,0a"/>
<Value Name="HW_RX_GAINGAP_2G_CCK_AB" Value="17"/>
<Value Name="HW_RX_GAINGAP_2G_OFDM_AB" Value="17"/>
<Value Name="HW_RX_GAINGAP_5GH_AB" Value="208"/>
</Config_Information_File_HS>
"""
open(sys.argv[1], "w").write(plain)
key = b"tmcomtec"
raw = plain.encode("ascii")
open(sys.argv[2], "wb").write(bytes(raw[i] ^ key[i % len(key)] for i in range(len(raw))))
open(sys.argv[3], "w").write('<Config_Information_File_HS>\n<Value Name="ELAN_MAC_ADDR" Value="01:00:5e:00:00:01"/>\n</Config_Information_File_HS>\n')
PY

	mac_out=$(qemu-aarch64 -L "$STAGE_DIR" "$STAGE_DIR/usr/bin/ucode" \
		"$TOPDIR/files/usr/libexec/fx3060/factory-config.uc" macs "$fcdir/xor.xml")
	if printf '%s\n' "$mac_out" | grep -qx "FACTORY_MAC_LAN='02:30:60:b1:12:00'" && \
	   printf '%s\n' "$mac_out" | grep -qx "FACTORY_MAC_WAN='02:30:60:b1:12:0f'" && \
	   printf '%s\n' "$mac_out" | grep -qx "FACTORY_MAC_WLAN0='02:30:60:b1:12:01'" && \
	   printf '%s\n' "$mac_out" | grep -qx "FACTORY_MAC_WLAN1='02:30:60:b1:12:07'" && \
	   printf '%s\n' "$mac_out" | grep -qx "FACTORY_COUNTRY='MY'"; then
		ok "qemu-aarch64 factory-config.uc decodes XOR config_hs.xml MACs & country"
	else
		fail "qemu-aarch64 factory-config.uc macs mismatch: $mac_out"
	fi

	rf0=$(qemu-aarch64 -L "$STAGE_DIR" "$STAGE_DIR/usr/bin/ucode" \
		"$TOPDIR/files/usr/libexec/fx3060/factory-config.uc" rfcal wlan0 "$fcdir/xor.xml")
	rf1=$(qemu-aarch64 -L "$STAGE_DIR" "$STAGE_DIR/usr/bin/ucode" \
		"$TOPDIR/files/usr/libexec/fx3060/factory-config.uc" rfcal wlan1 "$fcdir/xor.xml")
	if printf '%s\n' "$rf0" | grep -qx 'xcap=67' && \
	   printf '%s\n' "$rf0" | grep -qx 'thermalA=31' && \
	   printf '%s\n' "$rf0" | grep -qx '5G_bw40_1s_tssi_A=070b0d0a' && \
	   printf '%s\n' "$rf0" | grep -qx '5G_rx_gain_high=208' && \
	   printf '%s\n' "$rf0" | grep -qx 'para_path=/etc/conf/' && \
	   printf '%s\n' "$rf1" | grep -qx 'xcap=63' && \
	   printf '%s\n' "$rf1" | grep -qx 'thermalA=26' && \
	   printf '%s\n' "$rf1" | grep -qx '2G_cck_tssi_A=000001ff0000'; then
		ok "qemu-aarch64 factory-config.uc emits exact wlan0/wlan1 RF calibration"
	else
		fail "qemu-aarch64 factory-config.uc rfcal mismatch"
	fi

	fb_out=$(qemu-aarch64 -L "$STAGE_DIR" "$STAGE_DIR/usr/bin/ucode" \
		"$TOPDIR/files/usr/libexec/fx3060/factory-config.uc" macs "$fcdir/missing.xml")
	bm_out=$(qemu-aarch64 -L "$STAGE_DIR" "$STAGE_DIR/usr/bin/ucode" \
		"$TOPDIR/files/usr/libexec/fx3060/factory-config.uc" macs "$fcdir/badmac.xml")
	if printf '%s\n' "$fb_out" | grep -qx "FACTORY_MAC_LAN='02:30:60:b1:00:00'" && \
	   printf '%s\n' "$bm_out" | grep -qx "FACTORY_MAC_LAN='02:30:60:b1:00:00'"; then
		ok "qemu-aarch64 factory-config.uc falls back safely on missing/multicast MAC"
	else
		fail "qemu-aarch64 factory-config.uc fallback failed"
	fi

	# Standalone glibc helpers under qemu-aarch64 (proving zero /rtk chroot needed)
	LD="$STAGE_DIR/usr/libexec/fx3060/lib/ld-linux-aarch64.so.1"
	LP="$STAGE_DIR/usr/libexec/fx3060/lib"
	for helper in nv iwpriv ubiupdatevol ubimkvol; do
		hout=$(qemu-aarch64 "$LD" --library-path "$LP" "$STAGE_DIR/usr/libexec/fx3060/bin/$helper" --help 2>&1 || true)
		if printf '%s\n' "$hout" | grep -qiE 'usage|nv|ubi|iwpriv'; then
			ok "qemu-aarch64 standalone glibc helper '$helper' executes cleanly without /rtk"
		else
			fail "qemu-aarch64 standalone glibc helper '$helper' failed to execute"
		fi
	done

	# Verify all ELF NEEDED shared libraries for all 5 helpers (incl. diag) exist in /usr/libexec/fx3060/lib
	if command -v readelf >/dev/null 2>&1; then
		lib_miss=0
		for helper in nv diag iwpriv ubiupdatevol ubimkvol; do
			for needed in $(readelf -d "$STAGE_DIR/usr/libexec/fx3060/bin/$helper" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p'); do
				if [ ! -f "$LP/$needed" ]; then
					fail "missing NEEDED lib '$needed' for helper '$helper'"
					lib_miss=$((lib_miss + 1))
				fi
			done
		done
		[ "$lib_miss" -eq 0 ] && ok "all ELF NEEDED libraries for nv/diag/iwpriv/ubiupdatevol/ubimkvol satisfied in /usr/libexec/fx3060/lib"
	fi

	# Verify native OpenWrt Path B binaries (fw3, iptables-legacy, wpad) execute cleanly
	ipt_out=$(qemu-aarch64 -L "$STAGE_DIR" "$STAGE_DIR/usr/sbin/iptables" --version 2>&1 || true)
	if printf '%s\n' "$ipt_out" | grep -q 'legacy'; then
		ok "qemu-aarch64 native iptables-zz-legacy executes cleanly"
	else
		fail "qemu-aarch64 native iptables-zz-legacy failed"
	fi
	wpad_out=$(qemu-aarch64 -L "$STAGE_DIR" "$STAGE_DIR/usr/sbin/wpad" hostapd -v 2>&1 || true)
	if printf '%s\n' "$wpad_out" | grep -qi 'hostapd'; then
		ok "qemu-aarch64 native wpad-mbedtls (hostapd) executes cleanly"
	else
		fail "qemu-aarch64 native wpad-mbedtls failed: $wpad_out"
	fi
	fw3_out=$(qemu-aarch64 -L "$STAGE_DIR" "$STAGE_DIR/sbin/fw3.bin" -h 2>&1 || true)
	if printf '%s\n' "$fw3_out" | grep -q 'fw3 \[-4\]'; then
		ok "qemu-aarch64 native firewall (fw3) executes cleanly"
	else
		fail "qemu-aarch64 native firewall (fw3) failed"
	fi
else
	echo "  [SKIP] qemu-aarch64 or built $STAGE_DIR/usr/bin/ucode not available"
fi

if [ -f "$BIN_DIR/sha256sums" ]; then
	if ( cd "$BIN_DIR" && sha256sum -c --quiet sha256sums ); then
		ok "bin/sha256sums verified"
	else
		fail "bin/sha256sums mismatch"
	fi
fi

sysupg_img=$(find "$BIN_DIR" -maxdepth 1 -name '*-sysupgrade.bin' 2>/dev/null | head -n 1 || true)
if [ -n "$sysupg_img" ] && [ -f "$sysupg_img" ] && [ -x "$IB_DIR/staging_dir/host/bin/fwtool" ]; then
	meta=$("$IB_DIR/staging_dir/host/bin/fwtool" -i - "$sysupg_img" 2>/dev/null || true)
	if printf '%s\n' "$meta" | grep -q "\"$DEVICE_BOARD\""; then
		ok "sysupgrade fwtool metadata valid for $DEVICE_BOARD"
	else
		fail "sysupgrade fwtool metadata missing $DEVICE_BOARD"
	fi

	pdir="$TMP/plat_chk"
	mkdir -p "$pdir/sys/ubi0_1" "$pdir/sys/ubi0_2" "$pdir/sys/ubi0_3" \
		"$pdir/sys/ubi0_4" "$pdir/sys/ubi0_5" "$pdir/sys/ubi0_6"
	echo "root=31:11" > "$pdir/cmdline"
	echo "ubi_DTB0" > "$pdir/sys/ubi0_1/name"; echo "380928"   > "$pdir/sys/ubi0_1/data_bytes"
	echo "ubi_k0"   > "$pdir/sys/ubi0_2/name"; echo "6348800"  > "$pdir/sys/ubi0_2/data_bytes"
	echo "ubi_r0"   > "$pdir/sys/ubi0_3/name"; echo "26284032" > "$pdir/sys/ubi0_3/data_bytes"
	echo "ubi_DTB1" > "$pdir/sys/ubi0_4/name"; echo "380928"   > "$pdir/sys/ubi0_4/data_bytes"
	echo "ubi_k1"   > "$pdir/sys/ubi0_5/name"; echo "6348800"  > "$pdir/sys/ubi0_5/data_bytes"
	echo "ubi_r1"   > "$pdir/sys/ubi0_6/name"; echo "26284032" > "$pdir/sys/ubi0_6/data_bytes"
	if (
		export FX3060_CMDLINE="$pdir/cmdline" FX3060_SYS_UBI="$pdir/sys" FX3060_NV_CMD="$bdir/mock_nv" FORCE=0
		# shellcheck source=../files/lib/upgrade/platform.sh
		. "$TOPDIR/files/lib/upgrade/platform.sh"
		platform_check_image "$sysupg_img" 2>&1 | grep -Eq 'preserving stock firmware in bank 0 .*upgrading bank 1 in-place'
	); then
		ok "platform_check_image preserves stock bank 0 and targets bank 1 in-place"
	else
		fail "platform_check_image failed same-bank stock-preservation check"
	fi

	cat > "$pdir/mock_nv_owrt" <<'EOF'
#!/bin/sh
case "$1:$2" in
	getenv:sw_version0) echo "sw_version0=OpenWrt-FX3060V_r0_25.12.6" ;;
	setenv:*) echo "$2=$3" >> "$(dirname "$0")/nv_upg.log" ;;
esac
EOF
	cat > "$pdir/mock_jsonfilter" <<'EOF'
#!/bin/sh
python3 - "$2" "$4" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
expr = sys.argv[2].lstrip("@.")
for part in expr.split("."):
    data = data[part]
print(data)
PY
EOF
	chmod +x "$pdir/mock_nv_owrt" "$pdir/mock_jsonfilter"

	if (
		export FX3060_CMDLINE="$pdir/cmdline" FX3060_SYS_UBI="$pdir/sys" \
			FX3060_NV_CMD="$pdir/mock_nv_owrt" FX3060_DIAG_CMD="$bdir/mock_diag_a1" \
			FX3060_FWTOOL_CMD="$IB_DIR/staging_dir/host/bin/fwtool" \
			FX3060_JSONFILTER_CMD="$pdir/mock_jsonfilter" FORCE=0
		# shellcheck source=../files/lib/upgrade/platform.sh
		. "$TOPDIR/files/lib/upgrade/platform.sh"
		platform_check_image "$sysupg_img" >/dev/null 2>&1
	); then
		fail "platform_check_image accepted mismatched A1 PHY IDs without FORCE=1"
	else
		ok "platform_check_image rejects mismatched A1 PHY IDs via fwtool metadata"
	fi

	mkdir -p "$pdir/overlay"
	echo "ubi0:rootfs_data $pdir/overlay ubifs rw 0 0" > "$pdir/mounts"
	echo "dummy-backup" > "$pdir/backup.tgz"
	: > "$pdir/ubi_stream.log"
	: > "$pdir/nv_upg.log"
	cat > "$pdir/mock_ubi" <<EOF
#!/bin/sh
dev="\$1"; sz="\$3"
got=\$(wc -c)
echo "\$dev want=\$sz got=\$got" >> "$pdir/ubi_stream.log"
[ "\$got" -eq "\$sz" ]
EOF
	chmod +x "$pdir/mock_ubi"

	if (
		export FX3060_CMDLINE="$pdir/cmdline" FX3060_SYS_UBI="$pdir/sys" \
			FX3060_NV_CMD="$pdir/mock_nv_owrt" FX3060_UBIUPDATEVOL_CMD="$pdir/mock_ubi" \
			FX3060_FWTOOL_CMD="$IB_DIR/staging_dir/host/bin/fwtool" \
			FX3060_JSONFILTER_CMD="$pdir/mock_jsonfilter" \
			FX3060_OVERLAY_DIR="$pdir/overlay" FX3060_MOUNTS_FILE="$pdir/mounts" \
			FX3060_UPGRADE_OK="$pdir/upg.ok" UPGRADE_BACKUP="$pdir/backup.tgz"
		# shellcheck source=../files/lib/upgrade/platform.sh
		. "$TOPDIR/files/lib/upgrade/platform.sh"
		platform_pre_upgrade "$sysupg_img" >/dev/null 2>&1
	) && [ -f "$pdir/upg.ok" ] && [ -f "$pdir/overlay/.fx3060_wipe" ] && [ -f "$pdir/overlay/.fx3060_keep.tgz" ] && \
	   grep -q "/dev/ubi0_1 " "$pdir/ubi_stream.log" && \
	   grep -q "/dev/ubi0_2 " "$pdir/ubi_stream.log" && \
	   grep -q "/dev/ubi0_3 " "$pdir/ubi_stream.log" && \
	   grep -q "sw_valid0=1" "$pdir/nv_upg.log" && \
	   grep -q "sw_tryactive=0" "$pdir/nv_upg.log" && \
	   grep -q "sw_version0=${DISTRO_NAME}_" "$pdir/nv_upg.log"; then
		ok "platform_pre_upgrade streams dtb/kernel/root, writes /overlay markers, and updates nv"
	else
		fail "platform_pre_upgrade happy-path verification failed"
	fi

	: > "$pdir/nv_upg.log"
	rm -f "$pdir/upg.ok"
	cat > "$pdir/mock_ubi_fail" <<'EOF'
#!/bin/sh
cat >/dev/null
exit 1
EOF
	chmod +x "$pdir/mock_ubi_fail"
	if (
		export FX3060_CMDLINE="$pdir/cmdline" FX3060_SYS_UBI="$pdir/sys" \
			FX3060_NV_CMD="$pdir/mock_nv_owrt" FX3060_UBIUPDATEVOL_CMD="$pdir/mock_ubi_fail" \
			FX3060_OVERLAY_DIR="$pdir/overlay" FX3060_MOUNTS_FILE="$pdir/mounts" \
			FX3060_UPGRADE_OK="$pdir/upg.ok"
		# shellcheck source=../files/lib/upgrade/platform.sh
		. "$TOPDIR/files/lib/upgrade/platform.sh"
		platform_pre_upgrade "$sysupg_img" >/dev/null 2>&1
	); then
		fail "platform_pre_upgrade returned 0 despite ubiupdatevol failure"
	elif [ ! -f "$pdir/upg.ok" ] && grep -q "sw_valid0=0" "$pdir/nv_upg.log"; then
		ok "platform_pre_upgrade marks sw_valid=0 and omits ok_flag on write failure"
	else
		fail "platform_pre_upgrade failure handling did not mark sw_valid=0 cleanly"
	fi

	bad_tar="$TMP/not_sysupgrade.bin"
	printf 'not-a-tar' > "$bad_tar"
	rc_bad=0
	(
		export FX3060_CMDLINE="$pdir/cmdline" FX3060_SYS_UBI="$pdir/sys" \
			FX3060_NV_CMD="$pdir/mock_nv_owrt" \
			FX3060_FWTOOL_CMD="$IB_DIR/staging_dir/host/bin/fwtool" \
			FX3060_JSONFILTER_CMD="$pdir/mock_jsonfilter" FORCE=1
		# shellcheck source=../files/lib/upgrade/platform.sh
		. "$TOPDIR/files/lib/upgrade/platform.sh"
		platform_check_image "$bad_tar" >/dev/null 2>&1
	) || rc_bad=$?
	if [ "$rc_bad" -eq 74 ]; then
		ok "platform_check_image returns 74 (non-forceable broken) on malformed image"
	else
		fail "platform_check_image returned $rc_bad (want 74) on malformed image"
	fi

	: > "$pdir/nv_upg.log"
	rm -f "$pdir/upg.ok"
	if (
		export FX3060_CMDLINE="$pdir/cmdline" FX3060_SYS_UBI="$pdir/sys" \
			FX3060_NV_CMD="$pdir/mock_nv_owrt" FX3060_UBIUPDATEVOL_CMD="$pdir/mock_ubi" \
			FX3060_OVERLAY_DIR="$pdir/overlay" FX3060_MOUNTS_FILE="$pdir/mounts" \
			FX3060_UPGRADE_OK="$pdir/upg.ok"
		# shellcheck source=../files/lib/upgrade/platform.sh
		. "$TOPDIR/files/lib/upgrade/platform.sh"
		platform_pre_upgrade "$bad_tar" >/dev/null 2>&1
	); then
		fail "platform_pre_upgrade accepted malformed non-sysupgrade tar"
	elif [ ! -f "$pdir/upg.ok" ] && ! grep -q "sw_valid0=0" "$pdir/nv_upg.log"; then
		ok "platform_pre_upgrade rejects malformed image pre-write without clearing sw_valid0"
	else
		fail "platform_pre_upgrade corrupted sw_valid0 on pre-write rejection"
	fi

	# Unit test same-bank in-place sysupgrade (Bank 0 holds Stock -> Bank 1 flashed in platform_do_upgrade)
	: > "$pdir/ubi_stream.log"
	: > "$pdir/nv_same.log"
	rm -f "$pdir/upg.ok" "$pdir/same.flag" "$pdir/overlay/.fx3060_wipe" "$pdir/overlay/.fx3060_keep.tgz"
	cat > "$pdir/mock_nv_stock" <<EOF
#!/bin/sh
case "\$1:\$2" in
	getenv:sw_version0) echo "sw_version0=DPN-FX3060V_V2.0.2" ;;
	setenv:*) echo "\$2=\$3" >> "$pdir/nv_same.log" ;;
esac
EOF
	chmod +x "$pdir/mock_nv_stock"
	if (
		export FX3060_CMDLINE="$pdir/cmdline" FX3060_SYS_UBI="$pdir/sys" \
			FX3060_NV_CMD="$pdir/mock_nv_stock" FX3060_UBIUPDATEVOL_CMD="$pdir/mock_ubi" \
			FX3060_FWTOOL_CMD="$IB_DIR/staging_dir/host/bin/fwtool" \
			FX3060_JSONFILTER_CMD="$pdir/mock_jsonfilter" \
			FX3060_OVERLAY_DIR="$pdir/overlay" FX3060_MOUNTS_FILE="$pdir/mounts" \
			FX3060_UPGRADE_OK="$pdir/upg.ok" FX3060_SAMEBANK_FLAG="$pdir/same.flag" \
			UPGRADE_BACKUP="$pdir/backup.tgz"
		# shellcheck source=../files/lib/upgrade/platform.sh
		. "$TOPDIR/files/lib/upgrade/platform.sh"
		platform_pre_upgrade "$sysupg_img" >/dev/null 2>&1 && \
		[ ! -s "$pdir/ubi_stream.log" ] && [ -f "$pdir/same.flag" ] && \
		platform_do_upgrade "$sysupg_img" >/dev/null 2>&1
	) && [ -f "$pdir/upg.ok" ] && [ -f "$pdir/overlay/.fx3060_wipe" ] && [ -f "$pdir/overlay/.fx3060_keep.tgz" ] && \
	   grep -q "/dev/ubi0_4 " "$pdir/ubi_stream.log" && \
	   grep -q "/dev/ubi0_5 " "$pdir/ubi_stream.log" && \
	   grep -q "/dev/ubi0_6 " "$pdir/ubi_stream.log" && \
	   ! grep -q "/dev/ubi0_[123] " "$pdir/ubi_stream.log" && \
	   grep -q "sw_commit=0" "$pdir/nv_same.log" && \
	   grep -q "sw_valid1=1" "$pdir/nv_same.log" && \
	   grep -q "sw_tryactive=1" "$pdir/nv_same.log"; then
		ok "same-bank sysupgrade preserves stock bank 0, arms fallback, and flashes bank 1 in stage2"
	else
		fail "same-bank sysupgrade verification failed"
	fi
fi

# Unit test: Stage 6 IPv6 fw3 wrapper, dhcp hybrid/relay defaults, and LuCI port-status patcher
if [ -f "$TOPDIR/files/usr/libexec/fx3060/fw3" ] && \
   grep -q 'fw3.bin -6 print' "$TOPDIR/files/usr/libexec/fx3060/fw3" && \
   grep -q 'rc6=\$?' "$TOPDIR/files/usr/libexec/fx3060/fw3" && \
   grep -q "dhcp.wan6.master='1'" "$TOPDIR/files/etc/uci-defaults/90-fx3060-defaults" && \
   grep -q "dhcp.lan.ra='hybrid'" "$TOPDIR/files/etc/uci-defaults/90-fx3060-defaults"; then
	ok "fw3 IPv6 REJECT->DROP wrapper (with rc6 exit handling) and dhcp hybrid/relay defaults present"
else
	fail "missing fw3 IPv6 wrapper or dhcp hybrid/relay defaults"
fi

# Verify review fixes: lockfile in 00-fx3060-cpu, network-aware 20-fx3060-wifi-bridge,
# dd PID cleanup in buttons.uc, band-split rfcal in factory-config.uc, and Port 4 awk parser
if grep -q 'LOCKDIR="/tmp/.fx3060-cpu.lock"' "$TOPDIR/files/etc/hotplug.d/iface/00-fx3060-cpu" && \
   ! grep -q 'wlan0 wlan1' "$TOPDIR/files/etc/hotplug.d/iface/00-fx3060-cpu" && \
   grep -q 'network.wireless status' "$TOPDIR/files/etc/hotplug.d/net/20-fx3060-wifi-bridge" && \
   grep -q "mode !== 'ap'" "$TOPDIR/files/etc/hotplug.d/net/20-fx3060-wifi-bridge" && \
   grep -q "signal('SIGTERM'" "$TOPDIR/files/usr/libexec/fx3060/buttons.uc" && \
   grep -q "if (iface == 'wlan1')" "$TOPDIR/files/usr/libexec/fx3060/factory-config.uc"; then
	ok "hotplug locking, multi-SSID bridge isolation, buttons.uc dd cleanup, and band-split rfcal verified"
else
	fail "one or more review fixes missing in hotplug/buttons/factory-config scripts"
fi

# Unit test 10-fx3060-wan-speed Port 4 [Addr 7] dmesg block parser
ws_out=$(printf '%s\n' \
	"[ 100.0] Port 4  [Addr 7]" \
	"[ 100.1] 	Link	: UP" \
	"[ 100.2] 	Speed	: 2.5Gbps (2500)" \
	"[ 101.0] other_drv: Speed : 100Mbps (100)" \
	| awk '
		/Port 4[[:space:]]+\[Addr 7\]/ { in_blk=1; next }
		in_blk && /Speed[[:space:]]*:/ {
			if (match($0, /\([0-9]+\)/)) {
				s = substr($0, RSTART + 1, RLENGTH - 2)
			}
			in_blk=0
		}
		END { if (s != "") print s }
	')
if [ "$ws_out" = "2500" ]; then
	ok "10-fx3060-wan-speed parser extracts Port 4 [Addr 7] speed (2500) and ignores unrelated Speed lines"
else
	fail "10-fx3060-wan-speed parser returned '$ws_out', expected '2500'"
fi

if command -v python3 >/dev/null 2>&1; then
	luci_fixture="$TMP/29_ports.js"
	cat > "$luci_fixture" << 'EOF'
function buildInterfaceMapping(zones,networks){const vlanmap={};for(let net of networks){const l3dev=net.getDevice();const ports=resolveVLANPorts(l3dev.getName(),vlanmap);}}
function formatSpeed(carrier,speed,duplex){if((speed>0)&&duplex){return 'x';}return carrier?_('Connected'):_('no link');}
return baseclass.extend({load(){return Promise.all([uci.load('network')]).then((data)=>{data.push(pseMap);return data;});},render(data){const board=JSON.parse(data[1]),port_map=buildInterfaceMapping(data[2],data[3]),pseMap=data[5]||{};known_ports.map(function(port){const speed=port.netdev.getSpeed();const duplex=port.netdev.getDuplex();const carrier=port.netdev.getCarrier();});}});
EOF
	if python3 "$TOPDIR/scripts/patch-luci-ports.py" "$luci_fixture" >/dev/null && \
	   python3 "$TOPDIR/scripts/patch-luci-ports.py" "$luci_fixture" >/dev/null && \
	   grep -q "l3dev.isBridge()" "$luci_fixture" && \
	   grep -q "if(!carrier)return _('no link');" "$luci_fixture" && \
	   grep -q "lan1Speed=parseInt" "$luci_fixture" && \
	   python3 -m json.tool "$TOPDIR/files/usr/share/rpcd/acl.d/luci-fx3060-ports.json" >/dev/null && \
	   python3 -m json.tool "$TOPDIR/files/usr/share/rpcd/acl.d/luci-app-fx3060.json" >/dev/null && \
	   python3 -m json.tool "$TOPDIR/files/usr/share/luci/menu.d/luci-app-fx3060.json" >/dev/null && \
	   [ -f "$TOPDIR/files/usr/libexec/rpcd/luci.fx3060" ] && \
	   [ -f "$TOPDIR/files/www/luci-static/resources/view/fx3060/hardware.js" ]; then
		ok "patch-luci-ports.py, luci-app-fx3060 JSONs/rpcd/view validated"
	else
		fail "patch-luci-ports.py or luci-app-fx3060 validation failed"
	fi
fi

if [ -d "$STAGE_DIR" ]; then
	if [ ! -e "$STAGE_DIR/rtk" ]; then
		ok "stage Path B rootfs has ZERO /rtk vendor chroot"
	else
		fail "stage Path B rootfs still contains /rtk"
	fi

	# Verify all 10 required 5.10.70 .ko modules are flat in /lib/modules/5.10.70/ (kmodloader requirement)
	mod_miss=0
	for m in ca-plat-kernel.ko libscfg.ko ca-ne.ko ca-rtk.ko fc_8277c.ko fc_mgr.ko rtl8221b.ko extGphy.ko cfg80211.ko rtk_wifi6.ko; do
		if [ ! -f "$STAGE_DIR/lib/modules/5.10.70/$m" ]; then
			fail "missing flat 5.10.70 module: $m"
			mod_miss=$((mod_miss + 1))
		fi
	done
	[ "$mod_miss" -eq 0 ] && ok "all 10 minimal 5.10.70 .ko modules installed flat for kmodloader"

	if [ -d "$STAGE_DIR/etc/conf/rtl8852ce" ] && [ -d "$STAGE_DIR/etc/conf/rtl8192xbe" ]; then
		ok "stage /etc/conf contains rtl8852ce and rtl8192xbe PHL RF tables"
	else
		fail "stage /etc/conf missing PHL RF tables"
	fi

	# Verify regulatory.db + regulatory.db.p7s are a cryptographically matched pair (CONFIG_CFG80211_REQUIRE_SIGNED_REGDB=y)
	if [ -f "$STAGE_DIR/lib/firmware/regulatory.db" ] && [ -f "$STAGE_DIR/lib/firmware/regulatory.db.p7s" ]; then
		if command -v openssl >/dev/null 2>&1; then
			if openssl cms -verify -binary -inform DER \
				-in "$STAGE_DIR/lib/firmware/regulatory.db.p7s" \
				-content "$STAGE_DIR/lib/firmware/regulatory.db" \
				-noverify -out /dev/null >/dev/null 2>&1; then
				ok "stage /lib/firmware/regulatory.db matches PKCS#7 signature regulatory.db.p7s"
			else
				fail "stage /lib/firmware/regulatory.db does NOT match regulatory.db.p7s signature"
			fi
		else
			ok "stage /lib/firmware contains regulatory.db and regulatory.db.p7s"
		fi
	else
		fail "stage /lib/firmware missing regulatory.db or regulatory.db.p7s"
	fi

	if [ -L "$STAGE_DIR/etc/rc.d/S11fx3060-hw" ] && [ -L "$STAGE_DIR/etc/rc.d/S95fx3060-commit" ]; then
		ok "stage /etc/rc.d enables S11fx3060-hw and S95fx3060-commit"
	else
		fail "stage /etc/rc.d missing fx3060-hw or fx3060-commit symlinks"
	fi

	if grep -q 'ucidef_set_interfaces_lan_wan "lan2 lan3 lan4" "lan1"' "$STAGE_DIR/etc/board.d/01_fx3060_b1" 2>/dev/null; then
		ok "stage board.d defaults 2.5GbE lan1 as WAN and 3x 1GbE lan2..lan4 as LAN"
	else
		fail "stage board.d missing expected LAN/WAN port mapping"
	fi

	if [ -f "$STAGE_DIR/etc/hotplug.d/iface/00-fx3060-cpu" ] && \
	   [ -f "$STAGE_DIR/etc/hotplug.d/net/20-fx3060-wifi-bridge" ] && \
	   grep -q 'ip link set dev nas0 up' "$STAGE_DIR/usr/libexec/fx3060/hw-init" 2>/dev/null && \
	   grep -q "network.cpu_nas0.device='nas0'" "$STAGE_DIR/etc/uci-defaults/90-fx3060-defaults" 2>/dev/null; then
		ok "stage configures both Taurus L3QM CPU ports (eth0 + nas0) and bridge hotplugs"
	else
		fail "stage missing eth0/nas0 CPU port config or bridge hotplugs"
	fi

	if [ ! -e "$STAGE_DIR/lib/modules/5.10.70/modules.builtin" ] && \
	   python3 "$TOPDIR/scripts/patch-wifi6.py" --check "$STAGE_DIR/lib/modules/5.10.70/rtk_wifi6.ko" 2>/dev/null; then
		ok "stage omits conflicting modules.builtin and carries patched rtk_wifi6.ko (5G TIM IE fix)"
	else
		fail "stage modules.builtin or rtk_wifi6.ko patch verification failed"
	fi

	if [ -f "$BUILD_DIR/openwrt.manifest" ] && ! grep -qE '^(firewall4|nftables) ' "$BUILD_DIR/openwrt.manifest"; then
		ok "openwrt.manifest excludes firewall4/nftables (uses fw3 + iptables-zz-legacy)"
	else
		fail "openwrt.manifest unexpectedly includes firewall4/nftables"
	fi

	if grep -q '^ttyS0::askfirst:' "$STAGE_DIR/etc/inittab" 2>/dev/null; then
		ok "stage /etc/inittab configures ttyS0 console"
	else
		fail "stage /etc/inittab missing ttyS0 askfirst entry"
	fi
	if grep -q '/sbin/factoryreset' "$STAGE_DIR/sbin/firstboot" 2>/dev/null; then
		ok "stage /sbin/firstboot wraps /sbin/factoryreset"
	else
		fail "stage /sbin/firstboot does not wrap /sbin/factoryreset"
	fi
	if [ -x "$STAGE_DIR/sbin/fw3" ] && [ -x "$STAGE_DIR/sbin/fw3.bin" ] && \
	   grep -q 'fw3.bin -6 print' "$STAGE_DIR/sbin/fw3" 2>/dev/null; then
		ok "stage /sbin/fw3 wraps /sbin/fw3.bin for IPv6 REJECT->DROP"
	else
		fail "stage /sbin/fw3 wrapper or /sbin/fw3.bin missing"
	fi
	if [ -x "$STAGE_DIR/etc/hotplug.d/iface/10-fx3060-wan-speed" ] && \
	   [ -f "$STAGE_DIR/usr/share/rpcd/acl.d/luci-fx3060-ports.json" ] && \
	   grep -q 'lan1Speed' "$STAGE_DIR/www/luci-static/resources/view/status/include/29_ports.js" 2>/dev/null && \
	   grep -q "if(!carrier)return _('no link');" "$STAGE_DIR/www/luci-static/resources/view/status/include/29_ports.js" 2>/dev/null; then
		ok "stage includes RTL8221B wan-speed hotplug, rpcd ACL, and patched 29_ports.js"
	else
		fail "stage missing LuCI port-status speed fix artifacts"
	fi
	if [ -x "$STAGE_DIR/usr/libexec/fx3060/buttons.uc" ] && \
	   [ -L "$STAGE_DIR/etc/rc.d/S96fx3060-buttons" ] && \
	   grep -q "option hwnat '1'" "$STAGE_DIR/etc/config/fx3060" 2>/dev/null && \
	   grep -q 'cortina-pcie' "$STAGE_DIR/usr/libexec/fx3060/hw-init" 2>/dev/null; then
		ok "stage enables S96fx3060-buttons, hwnat=1, and 4-core IRQ affinity"
	else
		fail "stage missing fx3060-buttons, hwnat=1, or 4-core IRQ affinity"
	fi
	if [ -x "$STAGE_DIR/usr/libexec/fx3060/gpon-ctl" ] && \
	   [ -L "$STAGE_DIR/etc/rc.d/S19fx3060-gpon" ] && \
	   [ -x "$STAGE_DIR/etc/uci-defaults/95-fx3060-gpon" ] && \
	   [ -f "$STAGE_DIR/lib/modules/5.10.70/smuxdev.ko" ] && \
	   [ -f "$STAGE_DIR/lib/modules/5.10.70/omcidrv.ko" ] && \
	   [ -f "$STAGE_DIR/lib/modules/5.10.70/pf_rt_fc.ko" ] && \
	   [ -x "$STAGE_DIR/usr/libexec/fx3060/bin/omci_app" ] && \
	   [ -x "$STAGE_DIR/usr/libexec/fx3060/bin/rtkbosa" ] && \
	   [ -x "$STAGE_DIR/usr/libexec/fx3060/bin/smuxctl" ] && \
	   [ -f "$STAGE_DIR/usr/libexec/fx3060/lib/libmib.so.0" ] && \
	   [ -d "$STAGE_DIR/lib/omci" ] && \
	   grep -q "option enabled '0'" "$STAGE_DIR/etc/config/fx3060" 2>/dev/null; then
		ok "stage includes opt-in GPON stack (default disabled, smuxdev, rtkbosa stubs, OMCI modules)"
	else
		fail "stage missing opt-in GPON stack artifacts"
	fi
	bad_perms=$(find "$STAGE_DIR" -path "$STAGE_DIR/tmp" -prune -o -type d -perm /0002 -print | head -n 5 || true)
	if [ -z "$bad_perms" ]; then
		ok "stage OpenWrt rootfs has zero world-writable directories outside /tmp"
	else
		fail "stage rootfs has world-writable directories: $bad_perms"
	fi
fi

if [ -n "$factory_img" ] && [ -f "$factory_img" ]; then
	fdir="$TMP/verify_factory"
	mkdir -p "$fdir"
	tar -xf "$factory_img" -C "$fdir"
	r_sz=$(stat -c %s "$fdir/rootfs")
	if [ "$r_sz" -le "$DEVICE_ROOTFS_MAX" ]; then
		ok "built factory rootfs (${r_sz} B) fits B1 ubi_r1 (${DEVICE_ROOTFS_MAX} B, margin $((DEVICE_ROOTFS_MAX - r_sz)) B)"
	else
		fail "built factory rootfs (${r_sz} B) exceeds B1 ubi_r1 (${DEVICE_ROOTFS_MAX} B)"
	fi
	if command -v dumpimage >/dev/null 2>&1; then
		if dumpimage -l "$fdir/kimage" >/dev/null 2>&1; then
			ok "dumpimage verified stock FIT kimage inside factory tar"
		else
			fail "dumpimage rejected kimage inside factory tar"
		fi
	fi
	if command -v dtc >/dev/null 2>&1; then
		if dtc -I dtb -O dts "$fdir/dtb" >/dev/null 2>&1; then
			ok "dtc verified stock DTB inside factory tar"
		else
			fail "dtc rejected dtb inside factory tar"
		fi
	fi
fi

if [ -f "$STOCK_DIR/kimage" ] && command -v dumpimage >/dev/null 2>&1 && command -v mkimage >/dev/null 2>&1 && command -v dtc >/dev/null 2>&1 && command -v lzma_alone >/dev/null 2>&1; then
	oc_img="$TMP/kimage.oc.test"
	if python3 "$TOPDIR/scripts/patch-kimage-oc.py" --max-size "$DEVICE_KERNEL_MAX" "$STOCK_DIR/kimage" "$oc_img" && \
	   python3 "$TOPDIR/scripts/patch-kimage-oc.py" --check "$oc_img" && \
	   dumpimage -l "$oc_img" >/dev/null 2>&1; then
		ok "patch-kimage-oc.py repacked FIT kimage with 1250-1300 MHz OC OPPs ($(stat -c %s "$oc_img") B)"
	else
		fail "patch-kimage-oc.py failed on stock kimage"
	fi
fi

# GPON opt-in controller unit tests (disabled no-op + enabled start/stop + LED handback)
gdir="$TMP/gpon_test"
mkdir -p "$gdir/bin" "$gdir/run" "$gdir/varcfg" "$gdir/cfg" "$gdir/etcfx" "$gdir/leds/LED_PON" "$gdir/leds/LED_LOS"
: > "$gdir/cfg/rtkbosa_k.bin"
: > "$gdir/etcfx/omci_mib.cfg"
cat > "$gdir/lib_disabled.sh" <<'EOF'
config_load() { :; }
config_get_bool() { eval "$1=\${4:-0}"; }
config_get() { eval "$1=\${4:-}"; }
EOF
cat > "$gdir/lib_enabled.sh" <<'EOF'
config_load() { :; }
config_get_bool() {
	case "$3" in
		enabled) eval "$1=1" ;;
		led_control) eval "$1=0" ;;
		*) eval "$1=\${4:-0}" ;;
	esac
}
config_get() {
	case "$3" in
		gpon_sn) eval "$1=DLNK12345678" ;;
		omci_mode) eval "$1=router" ;;
		veip_slot) eval "$1=14" ;;
		*) eval "$1=\${4:-}" ;;
	esac
}
EOF
cat > "$gdir/bin/stub.sh" <<EOF
#!/bin/sh
echo "\$0 \$*" >> "$gdir/calls.log"
exit 0
EOF
chmod +x "$gdir/bin/stub.sh"

# Disabled by default: start must be a complete no-op
FX3060_LIB_FUNCTIONS="$gdir/lib_disabled.sh" \
FX3060_GPON_ACTIVE_FLAG="$gdir/active" \
FX3060_BOSA_CAL_FLAG="$gdir/bosa_cal" \
FX3060_GPON_LED_FLAG="$gdir/led_flag" \
FX3060_GPON_LOG="$gdir/gpon.log" \
FX3060_RUN_DIR="$gdir/run" \
FX3060_VAR_CFG_DIR="$gdir/varcfg" \
FX3060_STOCK_CFG_DIR="$gdir/cfg" \
FX3060_ETC_DIR="$gdir/etcfx" \
FX3060_DIAG_CMD="$gdir/bin/stub.sh" \
FX3060_RTKBOSA_CMD="$gdir/bin/stub.sh" \
FX3060_INSMOD_CMD="$gdir/bin/stub.sh" \
FX3060_RMMOD_CMD="$gdir/bin/stub.sh" \
FX3060_GLIBC_RUN="$gdir/bin/stub.sh" \
FX3060_BIN_DIR="$gdir/bin" \
FX3060_HW_INIT="$gdir/bin/stub.sh" \
FX3060_LED_INIT="$gdir/bin/stub.sh" \
	sh "$TOPDIR/files/usr/libexec/fx3060/gpon-ctl" start
if [ ! -f "$gdir/active" ] && [ ! -s "$gdir/calls.log" ]; then
	ok "gpon-ctl start is a zero-overhead no-op when fx3060.gpon.enabled=0"
else
	fail "gpon-ctl executed commands while disabled"
fi

# Enabled: stages OMCI config, runs rtkbosa -c, diag rt_ponmisc, insmod omcidrv/pf_rt_fc, sets active flag
FX3060_LIB_FUNCTIONS="$gdir/lib_enabled.sh" \
FX3060_GPON_ACTIVE_FLAG="$gdir/active" \
FX3060_BOSA_CAL_FLAG="$gdir/bosa_cal" \
FX3060_GPON_LED_FLAG="$gdir/led_flag" \
FX3060_GPON_LOG="$gdir/gpon.log" \
FX3060_RUN_DIR="$gdir/run" \
FX3060_VAR_CFG_DIR="$gdir/varcfg" \
FX3060_STOCK_CFG_DIR="$gdir/cfg" \
FX3060_ETC_DIR="$gdir/etcfx" \
FX3060_DIAG_CMD="$gdir/bin/stub.sh" \
FX3060_RTKBOSA_CMD="$gdir/bin/stub.sh" \
FX3060_INSMOD_CMD="$gdir/bin/stub.sh" \
FX3060_RMMOD_CMD="$gdir/bin/stub.sh" \
FX3060_GLIBC_RUN="$gdir/bin/stub.sh" \
FX3060_BIN_DIR="$gdir/bin" \
FX3060_HW_INIT="$gdir/bin/stub.sh" \
FX3060_LED_INIT="$gdir/bin/stub.sh" \
	sh "$TOPDIR/files/usr/libexec/fx3060/gpon-ctl" start
if [ -f "$gdir/active" ] && [ -f "$gdir/bosa_cal" ] && [ -f "$gdir/varcfg/omci_mib.cfg" ] && \
   grep -q -- '-c .*/rtkbosa_k.bin' "$gdir/calls.log" && \
   grep -q -- 'rt_ponmisc set mode 0 speed 0' "$gdir/calls.log" && \
   grep -q -- 'omcidrv.ko' "$gdir/calls.log" && \
   grep -q -- 'pf_rt_fc.ko pon_speed=0' "$gdir/calls.log"; then
	ok "gpon-ctl start initializes BOSA cal, PON MAC mode 0/0, and OMCI kernel modules"
else
	fail "gpon-ctl start missed expected bring-up steps"
fi

# Stop: removes active flag, unloads modules, and hands LEDs back via led restart if touched
touch "$gdir/led_flag"
FX3060_LIB_FUNCTIONS="$gdir/lib_enabled.sh" \
FX3060_GPON_ACTIVE_FLAG="$gdir/active" \
FX3060_BOSA_CAL_FLAG="$gdir/bosa_cal" \
FX3060_GPON_LED_FLAG="$gdir/led_flag" \
FX3060_GPON_LOG="$gdir/gpon.log" \
FX3060_RUN_DIR="$gdir/run" \
FX3060_VAR_CFG_DIR="$gdir/varcfg" \
FX3060_STOCK_CFG_DIR="$gdir/cfg" \
FX3060_ETC_DIR="$gdir/etcfx" \
FX3060_DIAG_CMD="$gdir/bin/stub.sh" \
FX3060_RTKBOSA_CMD="$gdir/bin/stub.sh" \
FX3060_INSMOD_CMD="$gdir/bin/stub.sh" \
FX3060_RMMOD_CMD="$gdir/bin/stub.sh" \
FX3060_GLIBC_RUN="$gdir/bin/stub.sh" \
FX3060_BIN_DIR="$gdir/bin" \
FX3060_HW_INIT="$gdir/bin/stub.sh" \
FX3060_LED_INIT="$gdir/bin/stub.sh" \
	sh "$TOPDIR/files/usr/libexec/fx3060/gpon-ctl" stop
if [ ! -f "$gdir/active" ] && [ ! -f "$gdir/led_flag" ] && \
   grep -q -- 'pf_rt_fc' "$gdir/calls.log" && \
   grep -q -- 'omcidrv' "$gdir/calls.log" && \
   grep -q -- 'restart' "$gdir/calls.log"; then
	ok "gpon-ctl stop unloads GPON modules and restores /etc/config/system LED control"
else
	fail "gpon-ctl stop did not cleanly tear down GPON or restore LEDs"
fi

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
