#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Surgical fixes for Realtek rtk_wifi6.ko under upstream OpenWrt hostapd.

Patch 1 — _update_beacon() (0x0cf35c): 5 GHz beacon TIM IE corruption.
  rtk_wifi6.ko unconditionally skips 3 bytes after the Supported Rates IE
  (0x01), assuming a 3-byte DS Parameter Set IE (0x03 0x01 ch) always follows.
  That holds on 2.4 GHz, but on 5 GHz hostapd omits DS Params and starts
  beacon_tail with Country (0x07) or RSN (0x30), causing rtk_wifi6 to splice
  the 6-byte TIM IE (0x05 0x04 ...) 3 bytes into the Country/RSN IE and
  corrupt the entire rest of the 5 GHz beacon frame.
  Fix: inspect the next IE tag byte and add +3 only if tag == 3.

Patch 2 — check_assoc_rsp_by_hostapd() (0x08aba0): WPA3-SAE cached-PMKID
  missing Association Response.
  When a STA reconnects with a PMKID in its AssocReq RSN IE,
  rtw_ap_parse_sta_security_ie() sets sta->has_pmkid ([sta+0x3374]=1) and
  check_assoc_rsp_by_hostapd() returns 1, causing OnAssocReq() to skip
  issue_asocrsp() and wait for Realtek's vendor-patched hostapd 2.9 to send
  AssocRsp via mgmt_tx. Upstream OpenWrt hostapd 2.12 is standard FullMAC
  nl80211: on NL80211_CMD_NEW_STATION it assumes the driver already sent
  AssocRsp and immediately transmits EAPOL 1/4 while the STA is still waiting
  for AssocRsp, causing 4x EAPOL-Key timeouts and duplicate AssocReq retries
  ("PHL: ERROR phl_update_media_status STA had connected").
  Fix: change `cbz w0, 0x8abc8` (0x340000c0) at 0x08abb0 to `b 0x8abc8`
  (0x14000006) so OnAssocReq() always sends AssocRsp for PMKID reconnects
  while preserving the 802.11r FT branch at 0x08abc8.
"""

import argparse
import struct
import sys

PATCHES = (
    (
        "5GHz beacon TIM IE",
        0x0CF35C,
        (
            0x11000F20,  # add  w0, w25, #0x3
            0x11000F39,  # add  w25, w25, #0x3
            0x8B190399,  # add  x25, x28, w25, uxtw
            0x91401261,  # add  x1, x19, #0x4000
            0x91254021,  # add  x1, x1, #0x950
            0xB9409C3A,  # ldr  w26, [x1, #0x9c]
            0xB9407FE1,  # ldr  w1, [sp, #0x7c]
            0x4B01035A,  # sub  w26, w26, w1
            0x4B00035A,  # sub  w26, w26, w0
        ),
        (
            0x38794B80,  # ldrb w0, [x28, w25, uxtw]  (read next IE tag)
            0x71000C1F,  # cmp  w0, #3               (WLAN_EID_DS_PARAMS?)
            0x52800060,  # mov  w0, #3
            0x1A9F0000,  # csel w0, w0, wzr, eq      (skip 3 only if tag == 3)
            0x0B000320,  # add  w0, w25, w0
            0x8B000399,  # add  x25, x28, w0, uxtw
            0xB85F035A,  # ldur w26, [x26, #-0x10]   (bcn_len at x19+0x49ec; x26=x19+0x49fc)
            0x4B00035A,  # sub  w26, w26, w0
            0xD503201F,  # nop
        ),
    ),
    (
        "PMKID AssocRsp",
        0x08ABA0,
        (
            0xD503233F,  # paciasp
            0xAA0003E2,  # mov  x2, x0
            0x91400C20,  # add  x0, x1, #0x3, lsl #12
            0x394DD000,  # ldrb w0, [x0, #884]       (sta->has_pmkid)
            0x340000C0,  # cbz  w0, 0x8abc8
            0x91401040,  # add  x0, x2, #0x4, lsl #12
            0x9120A000,  # add  x0, x0, #0x828
            0x39533403,  # ldrb w3, [x0, #1229]
            0x52800020,  # mov  w0, #0x1
            0x34000103,  # cbz  w3, 0x8abe4
        ),
        (
            0xD503233F,  # paciasp
            0xAA0003E2,  # mov  x2, x0
            0x91400C20,  # add  x0, x1, #0x3, lsl #12
            0x394DD000,  # ldrb w0, [x0, #884]       (sta->has_pmkid)
            0x14000006,  # b    0x8abc8              (always let driver send AssocRsp)
            0x91401040,  # add  x0, x2, #0x4, lsl #12
            0x9120A000,  # add  x0, x0, #0x828
            0x39533403,  # ldrb w3, [x0, #1229]
            0x52800020,  # mov  w0, #0x1
            0x34000103,  # cbz  w3, 0x8abe4
        ),
    ),
)


def find_elf_text_section(data: bytes) -> tuple[int, int]:
    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        raise ValueError("not a 64-bit little-endian ELF object")
    e_shoff = struct.unpack_from("<Q", data, 40)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
    str_sh_off = struct.unpack_from("<Q", data, e_shoff + e_shstrndx * e_shentsize + 24)[0]
    str_sh_sz = struct.unpack_from("<Q", data, e_shoff + e_shstrndx * e_shentsize + 32)[0]
    shstr = data[str_sh_off : str_sh_off + str_sh_sz]
    for idx in range(e_shnum):
        ent = e_shoff + idx * e_shentsize
        sh_name, sh_type = struct.unpack_from("<II", data, ent)
        sh_offset, sh_size = struct.unpack_from("<QQ", data, ent + 24)
        end = shstr.find(b"\x00", sh_name)
        name = shstr[sh_name:end].decode("ascii", "replace")
        if name == ".text" and sh_type == 1:
            return sh_offset, sh_size
    raise ValueError(".text section not found in ELF")


def locate_target(
    data: bytes,
    text_off: int,
    text_sz: int,
    name: str,
    func_offset: int,
    orig_insns: tuple[int, ...],
    patch_insns: tuple[int, ...],
) -> tuple[int, str]:
    n = len(orig_insns)
    orig_bytes = struct.pack(f"<{n}I", *orig_insns)
    patch_bytes = struct.pack(f"<{n}I", *patch_insns)
    size = n * 4

    # Fast path: known V2.0.2 offset
    fast = text_off + func_offset
    if fast + size <= text_off + text_sz:
        chunk = data[fast : fast + size]
        if chunk == patch_bytes:
            return fast, "patched"
        if chunk == orig_bytes:
            return fast, "orig"

    # Fallback: unique opcode sequence scan inside .text
    text = data[text_off : text_off + text_sz]
    for state, needle in (("patched", patch_bytes), ("orig", orig_bytes)):
        first = text.find(needle)
        if first != -1:
            if text.find(needle, first + 4) != -1:
                raise ValueError(f"[{name}] ambiguous {state} opcode sequence in .text")
            if first % 4 != 0:
                raise ValueError(
                    f"[{name}] unaligned {state} opcode sequence at .text+0x{first:x}"
                )
            return text_off + first, state

    raise ValueError(f"[{name}] expected opcode sequence not found in .text")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("ko_path", help="path to rtk_wifi6.ko")
    ap.add_argument("--check", action="store_true", help="verify all patches are already applied")
    args = ap.parse_args()

    with open(args.ko_path, "r+b") as f:
        data = f.read()
        text_off, text_sz = find_elf_text_section(data)
        pending: list[tuple[int, bytes]] = []
        for name, func_offset, orig_insns, patch_insns in PATCHES:
            try:
                target, state = locate_target(
                    data, text_off, text_sz, name, func_offset, orig_insns, patch_insns
                )
            except ValueError as e:
                sys.stderr.write(f"rtk_wifi6.ko: {e}\n")
                return 1
            if state == "orig":
                if args.check:
                    sys.stderr.write(f"rtk_wifi6.ko [{name}] is not patched at 0x{target:x}\n")
                    return 1
                pending.append((target, struct.pack(f"<{len(patch_insns)}I", *patch_insns)))
        for target, patch_bytes in pending:
            f.seek(target)
            f.write(patch_bytes)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
