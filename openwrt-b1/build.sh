#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Top-level builder for D-Link DPN-FX3060V (B1) OpenWrt 25.12 Path B image.
#
# Usage:
#   ./build.sh                  # run: fetch stock rootfs assemble firmware
#   ./build.sh <step>...        # run specific step(s)
#   ./build.sh test             # run offline test suite
#   ./build.sh clean            # remove build/ and bin/ (keep dl/)
#   ./build.sh distclean        # remove build/, bin/, and dl/

set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=scripts/lib.sh
. scripts/lib.sh

steps="${*:-all}"
for step in $steps; do
	case "$step" in
		all)
			"$0" fetch stock rootfs assemble firmware
			;;
		fetch)
			scripts/fetch-imagebuilder.sh
			;;
		stock)
			scripts/extract-stock.sh
			;;
		rootfs)
			scripts/build-rootfs.sh
			;;
		assemble)
			scripts/assemble.sh
			;;
		firmware)
			scripts/mkfw.sh
			;;
		test)
			tests/run.sh
			;;
		clean)
			rm -rf "$BUILD_DIR" "$BIN_DIR"
			;;
		distclean)
			rm -rf "$BUILD_DIR" "$BIN_DIR" "$DL_DIR"
			;;
		*)
			die "unknown step '$step' (all fetch stock rootfs assemble firmware test clean distclean)"
			;;
	esac
done
