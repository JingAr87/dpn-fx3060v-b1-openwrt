#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Unlock RTL8277C Cortex-A55 overclock OPP steps (1250-1300 MHz) in Bank 1 FIT kimage.

The stock 5.10.70 Cortina clock driver (rtl8277c_pll_set_rate / rtl8277c_clk_cpu_daemon)
caps cpu_daemon at 1200 MHz (48 * 25 MHz) and fills an 8-slot CPU_DAEMON lookup table at
Image+0x7d9f18 (immediately followed by rtl8277c_pll_ops at 0x7d9f58, so the table must
be updated strictly in-place within its 8 slots).

Live 1.0V silicon characterization on DPN-FX3060V B1:
  - 1250 MHz (prediv=5, divn=250): 100% stable under 4-core 5.12 GiB SHA-256 stress
  - 1275 MHz (prediv=5, divn=255): 1.0V silicon ceiling (experimental for better bins)
  - 1300 MHz (prediv=3, divn=156): experimental for better bins

This script repacks the unsigned FIT kimage (using LZMA SDK `lzma_alone e -d23`, matching
U-Boot's explicit-size non-EOS LZMA stream) with:
  1) clk_set_max_rate lifted from 1200 MHz to 2000 MHz (keeping 400 MHz min) at 0x35ac68
  2) PLL table (0x7d9eb8) + switch cases (0x35a7e4..0x35a8c8) adding 1275 & 1300 MHz
     (keeping 1600 MHz PLL slot intact so 800 MHz = 1600/2 works!)
  3) In-place 8-slot CPU_DAEMON table at 0x7d9f18:
       400, 800, 1000, 1100, 1200, 1250, 1275, 1300 MHz
  4) Matching 8-entry operating-points in cpu@0..cpu@300 of the FIT-embedded DTB.

Boot default frequency remains 1000 MHz (hw-init enforces <=1200 MHz on boot).
"""

import argparse
import lzma
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile

PLL_TABLE_OFFSET = 0x7D9EB8
CPU_TABLE_OFFSET = 0x7D9F18
CLK_RANGE_OFFSET = 0x35AC68

ORIG_CLK_RANGE = (
    0xD2800616,  # mov x22, #0x30  (48 * 25 MHz = 1200 MHz max)
    0xD2800077,  # mov x23, #0x3   (1200 / 3    =  400 MHz min)
)

OC_CLK_RANGE = (
    0xD2800A16,  # mov x22, #0x50  (80 * 25 MHz = 2000 MHz max)
    0xD28000B7,  # mov x23, #0x5   (2000 / 5    =  400 MHz min)
)


def _mov_w(rd: int, imm16: int) -> int:
    return 0x52800000 | ((imm16 & 0xFFFF) << 5) | (rd & 31)


def _cmp_x(rn: int, imm12: int) -> int:
    return 0xF100001F | ((imm12 & 0xFFF) << 10) | ((rn & 31) << 5)


# Replace the 1800 MHz (mult=72) and 2000 MHz (mult=80) PLL cases with 1275 (51) and 1300 (52) MHz,
# preserving 1000, 1100, 1200, 1250, 1400, and 1600 MHz (1600/2 = 800 MHz).
PLL_SWITCH_PATCHES = (
    (0x35A7E4, _cmp_x(3, 72), _cmp_x(3, 51)),       # case 51 (1275 MHz)
    (0x35A7EC, _cmp_x(3, 80), _cmp_x(3, 52)),       # case 52 (1300 MHz)
    (0x35A8C4, _mov_w(20, 3), _mov_w(20, 5)),       # 1275 MHz: prediv=5
    (0x35A8C8, _mov_w(19, 216), _mov_w(19, 255)),   # 1275 MHz: divn=255
    (0x35A7F4, _mov_w(20, 2), _mov_w(20, 3)),       # 1300 MHz: prediv=3
    (0x35A7F8, _mov_w(19, 160), _mov_w(19, 156)),   # 1300 MHz: divn=156
)

STOCK_PLL_TABLE = (
    (40, 5, 200),  # 1000 MHz
    (44, 5, 220),  # 1100 MHz
    (48, 5, 240),  # 1200 MHz
    (50, 5, 250),  # 1250 MHz
    (56, 3, 168),  # 1400 MHz
    (64, 3, 192),  # 1600 MHz
    (72, 3, 216),  # 1800 MHz
    (80, 2, 160),  # 2000 MHz
)

OC_PLL_TABLE = (
    (40, 5, 200),  # 1000 MHz
    (44, 5, 220),  # 1100 MHz
    (48, 5, 240),  # 1200 MHz
    (50, 5, 250),  # 1250 MHz
    (56, 3, 168),  # 1400 MHz
    (64, 3, 192),  # 1600 MHz (used for 800 MHz = 1600 / 2)
    (51, 5, 255),  # 1275 MHz (OC)
    (52, 3, 156),  # 1300 MHz (OC)
)

STOCK_CPU_TABLE = (
    (48, 3),  # 400 MHz
    (50, 2),  # 625 MHz
    (56, 2),  # 700 MHz
    (64, 2),  # 800 MHz
    (72, 2),  # 900 MHz
    (40, 1),  # 1000 MHz
    (44, 1),  # 1100 MHz
    (48, 1),  # 1200 MHz
)

OC_CPU_TABLE = (
    (48, 3),  # 400 MHz (power save)
    (64, 2),  # 800 MHz (mid)
    (40, 1),  # 1000 MHz (stock default)
    (44, 1),  # 1100 MHz
    (48, 1),  # 1200 MHz (stock max)
    (50, 1),  # 1250 MHz (verified OC)
    (51, 1),  # 1275 MHz (experimental OC)
    (52, 1),  # 1300 MHz (experimental OC)
)

OC_OPP_HEX_FULL = (
    "0x13d620 0xf4240 "  # 1300 MHz @ 1.0V
    "0x137478 0xf4240 "  # 1275 MHz @ 1.0V
    "0x1312d0 0xf4240 "  # 1250 MHz @ 1.0V
    "0x124f80 0xf4240 "  # 1200 MHz @ 1.0V
    "0x10c8e0 0xf4240 "  # 1100 MHz @ 1.0V
    "0xf4240 0xf4240 "   # 1000 MHz @ 1.0V
    "0xc3500 0xf4240 "   #  800 MHz @ 1.0V
    "0x61a80 0xf4240"    #  400 MHz @ 1.0V
)

STOCK_OPP_PATTERN = (
    r"operating-points = <"
    r"(0x124f80 0xf4240 0x10c8e0 0xf4240 0xf4240 0xf4240 "
    r"0xdbba0 0xf4240 0xc3500 0xf4240 0xaae60 0xf4240 "
    r"0x98968 0xf4240 0x61a80 0xf4240)>;")

FIT_ITS_TEMPLATE = """/dts-v1/;

/ {
\tdescription = "U-boot FitImage for RTK arm64 kernel";
\t#address-cells = <1>;

\timages {
\t\tdescription = "One kernel and dtb";

\t\tkernel {
\t\t\tdescription = "Linux Kernel";
\t\t\tdata = /incbin/("kernel.lzma");
\t\t\ttype = "kernel";
\t\t\tarch = "arm64";
\t\t\tos = "linux";
\t\t\tcompression = "lzma";
\t\t\tload = <0x00>;
\t\t\tentry = <0x00>;
\t\t};

\t\tfdt-1 {
\t\t\tdescription = "Flattened Device Tree blob";
\t\t\tdata = /incbin/("fdt.dtb");
\t\t\ttype = "flat_dt";
\t\t\tload = <0x1000000>;
\t\t\tarch = "arm64";
\t\t\tcompression = "none";
\t\t};
\t};

\tconfigurations {
\t\tdefault = "conf-1";

\t\tconf-1 {
\t\t\tdescription = "Boot Linux kernel with FDT blob";
\t\t\tkernel = "kernel";
\t\t\tfdt = "fdt-1";
\t\t};
\t};
};
"""


def pack_u32_tuples(rows: tuple[tuple[int, ...], ...]) -> bytes:
    fmt = "<" + "I" * len(rows[0])
    return b"".join(struct.pack(fmt, *r) for r in rows)


def check_block(image: bytes, offset: int, orig: bytes, patched: bytes, label: str) -> str:
    chunk = image[offset : offset + len(orig)]
    if chunk == patched:
        return "patched"
    if chunk == orig:
        return "orig"
    raise ValueError(f"[{label}] unexpected bytes at Image+0x{offset:x}")


def check_switch_patches(image: bytes) -> str:
    states = set()
    for off, orig, new in PLL_SWITCH_PATCHES:
        got = struct.unpack_from("<I", image, off)[0]
        if got == new:
            states.add("patched")
        elif got == orig:
            states.add("orig")
        else:
            raise ValueError(f"[pll_switch] unexpected insn 0x{got:08x} at Image+0x{off:x}")
    if len(states) != 1:
        raise ValueError(f"[pll_switch] mixed patch state: {states}")
    return states.pop()


def compress_uboot_lzma(raw: bytes, td: str) -> bytes:
    """Compress with LZMA SDK `lzma_alone e -d23` (explicit size, no EOS marker) for U-Boot."""
    lzma_bin = shutil.which("lzma_alone")
    if not lzma_bin:
        raise RuntimeError("missing required host tool: lzma_alone (install package 'lzma-alone')")
    raw_path = os.path.join(td, "Image.raw")
    out_path = os.path.join(td, "Image.lzma")
    with open(raw_path, "wb") as f:
        f.write(raw)
    subprocess.run(
        [lzma_bin, "e", raw_path, out_path, "-d23"],
        check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    )
    with open(out_path, "rb") as f:
        return f.read()


def patch_dts_opps(dts_text: str) -> tuple[str, str]:
    if "0x13d620 0xf4240 0x137478 0xf4240 0x1312d0 0xf4240" in dts_text:
        return dts_text, "patched"
    new_text, count = re.subn(
        STOCK_OPP_PATTERN,
        f"operating-points = <{OC_OPP_HEX_FULL}>;",
        dts_text,
    )
    if count != 4:
        raise ValueError(f"expected 4 CPU operating-points nodes in DTB, matched {count}")
    return new_text, "orig"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("kimage_in", help="input FIT kimage")
    ap.add_argument("kimage_out", nargs="?", help="output FIT kimage (defaults to in-place)")
    ap.add_argument("--check", action="store_true", help="verify OC OPPs are already present")
    ap.add_argument("--max-size", type=int, default=4194304, help="max kimage bytes (default 4 MiB)")
    args = ap.parse_args()

    out_path = args.kimage_out or args.kimage_in

    for tool in ("dumpimage", "dtc", "mkimage"):
        if not shutil.which(tool):
            sys.stderr.write(f"missing required host tool: {tool}\n")
            return 1

    with tempfile.TemporaryDirectory(prefix="fx3060-kimage-") as td:
        klzma = os.path.join(td, "kernel.lzma")
        dtb_in = os.path.join(td, "fdt-in.dtb")
        dts_in = os.path.join(td, "fdt-in.dts")
        dts_out = os.path.join(td, "fdt-out.dts")
        dtb_out = os.path.join(td, "fdt.dtb")
        its_path = os.path.join(td, "fit.its")
        fit_out = os.path.join(td, "kimage.fit")

        subprocess.run(
            ["dumpimage", "-T", "flat_dt", "-p", "0", "-o", klzma, args.kimage_in],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
        )
        subprocess.run(
            ["dumpimage", "-T", "flat_dt", "-p", "1", "-o", dtb_in, args.kimage_in],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
        )

        with open(klzma, "rb") as f:
            raw_image = bytearray(lzma.decompress(f.read()))

        orig_pll = pack_u32_tuples(STOCK_PLL_TABLE)
        oc_pll = pack_u32_tuples(OC_PLL_TABLE)
        orig_cpu = pack_u32_tuples(STOCK_CPU_TABLE)
        oc_cpu = pack_u32_tuples(OC_CPU_TABLE)
        orig_rng = struct.pack("<2I", *ORIG_CLK_RANGE)
        oc_rng = struct.pack("<2I", *OC_CLK_RANGE)

        s_pll = check_block(raw_image, PLL_TABLE_OFFSET, orig_pll, oc_pll, "pll_table")
        s_cpu = check_block(raw_image, CPU_TABLE_OFFSET, orig_cpu, oc_cpu, "cpu_table")
        s_rng = check_block(raw_image, CLK_RANGE_OFFSET, orig_rng, oc_rng, "clk_range")
        s_sw = check_switch_patches(raw_image)

        subprocess.run(
            ["dtc", "-q", "-I", "dtb", "-O", "dts", "-o", dts_in, dtb_in],
            check=True,
        )
        with open(dts_in, "r", encoding="utf-8") as f:
            dts_text = f.read()

        new_dts, s_dts = patch_dts_opps(dts_text)
        all_patched = (s_pll == s_cpu == s_rng == s_sw == s_dts == "patched")

        if args.check:
            if all_patched:
                return 0
            sys.stderr.write(
                f"kimage not patched (pll={s_pll}, cpu={s_cpu}, rng={s_rng}, sw={s_sw}, dtb={s_dts})\n"
            )
            return 1

        if all_patched:
            if os.path.abspath(out_path) != os.path.abspath(args.kimage_in):
                shutil.copy2(args.kimage_in, out_path)
            return 0

        if s_pll == "orig":
            raw_image[PLL_TABLE_OFFSET : PLL_TABLE_OFFSET + len(oc_pll)] = oc_pll
        if s_cpu == "orig":
            raw_image[CPU_TABLE_OFFSET : CPU_TABLE_OFFSET + len(oc_cpu)] = oc_cpu
        if s_rng == "orig":
            raw_image[CLK_RANGE_OFFSET : CLK_RANGE_OFFSET + len(oc_rng)] = oc_rng
        if s_sw == "orig":
            for off, _, new in PLL_SWITCH_PATCHES:
                struct.pack_into("<I", raw_image, off, new)

        new_klzma = compress_uboot_lzma(bytes(raw_image), td)
        with open(klzma, "wb") as f:
            f.write(new_klzma)

        with open(dts_out, "w", encoding="utf-8") as f:
            f.write(new_dts)
        subprocess.run(
            ["dtc", "-q", "-I", "dts", "-O", "dtb", "-o", dtb_out, dts_out],
            check=True,
        )

        with open(its_path, "w", encoding="utf-8") as f:
            f.write(FIT_ITS_TEMPLATE)

        subprocess.run(
            ["mkimage", "-q", "-f", its_path, fit_out],
            check=True,
        )

        fit_sz = os.path.getsize(fit_out)
        if fit_sz > args.max_size:
            sys.stderr.write(f"repacked kimage too large: {fit_sz} > {args.max_size}\n")
            return 1

        shutil.copy2(fit_out, out_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
