#!/usr/bin/env python3
"""
Read-only ARM Trusted Firmware FIP ToC parser & BL33 (U-Boot) feature inspector.
Maps FIP UUIDs (TBBR certs vs firmware payloads), decompresses BL33 if needed,
and checks U-Boot strings for FIT signature verification and autoboot behavior.
"""
import lzma
import gzip
import os
import re
import struct
import sys
import uuid

# Standard ARM Trusted Firmware FIP UUIDs
ATF_UUIDS = {
    "d6d0eea7-eafc-4d58-9782-9934f234b6e4": "TRUSTED_BOOT_FW_BL2",
    "659227e3-f32d-4c7e-ac5a-04f0351f8c8b": "SCP_FW_SCP_BL2",
    "47d4086d-4cfe-4698-9b95-2950cbbd5a00": "EL3_RUNTIME_FW_BL31",
    "05d0e189-dc53-4713-8d2b-500a4b7a3e38": "SECURE_PAYLOAD_BL32",
    "a7cfefa7-ea63-46f8-bc7d-169610b01113": "NON_TRUSTED_FW_BL33",
    "a7eed0d6-eafc-4bd5-9782-9934f234b6e4": "NON_TRUSTED_FW_BL33 (U-Boot)",
    "0becf95f-224d-4d3e-a544-c39d81c73f0a": "TRUSTED_BOOT_FW_BL2",
    "47d4086d-4cfe-4698-9b95-2950cbbd5a00": "EL3_RUNTIME_FW_BL31",
    "6d08d447-fe4c-4698-9b95-2950cbbd5a00": "EL3_RUNTIME_FW_BL31",
    # TBBR Key & Content Certificates (from firmware_image_package.h)
    "71408790-846f-11e4-820b-0002a5d5c51b": "ROT_KEY_CERT",
    "90e899a6-635d-11e4-8d8c-0002a5d5c51b": "TRUSTED_KEY_CERT",
    "a21e7d50-635f-11e4-8d8c-0002a5d5c51b": "SCP_FW_KEY_CERT",
    "ccbeb88a-635f-11e4-b205-0002a5d5c51b": "SOC_FW_KEY_CERT",
    "2a83d534-6360-11e4-9f88-0002a5d5c51b": "TRUSTED_OS_FW_KEY_CERT",
    "038a592a-6361-11e4-b42d-0002a5d5c51b": "NON_TRUSTED_FW_KEY_CERT",
    "f6c1a8d6-635d-11e4-a7b3-0002a5d5c51b": "TRUSTED_BOOT_FW_CERT",
    "0462e6a2-635f-11e4-98b4-0002a5d5c51b": "SCP_FW_CONTENT_CERT",
    "e2b2e4fc-635f-11e4-821b-0002a5d5c51b": "SOC_FW_CONTENT_CERT",
    "11449fa4-6360-11e4-8728-0002a5d5c51b": "TRUSTED_OS_FW_CONTENT_CERT",
    "f3c1c48e-6360-11e4-a7d1-0002a5d5c51b": "NON_TRUSTED_FW_CONTENT_CERT",
    "d9f2b7db-6294-11e5-9f8d-0002a5d5c51b": "FWU_CERT",
}


def uuid_from_fip_bytes(raw16: bytes) -> str:
    # ATF uuid_t uses mixed-endian (uint32 LE, uint16 LE, uint16 LE, 8 bytes BE)
    return str(uuid.UUID(bytes_le=raw16))


def parse_fip(data: bytes, fip_off: int):
    magic, serial, flags = struct.unpack_from("<IIQ", data, fip_off)
    print(f"=== FIP @ 0x{fip_off:x} (magic=0x{magic:08x}, serial=0x{serial:08x}, flags=0x{flags:016x}) ===")
    pos = fip_off + 16
    entries = []
    idx = 0
    while pos + 40 <= len(data):
        u_raw = data[pos : pos + 16]
        off_addr, size, eflags = struct.unpack_from("<QQQ", data, pos + 16)
        pos += 40
        if u_raw == b"\x00" * 16:
            print(f"  [END] ToC terminator (total FIP size = 0x{off_addr:x} = {off_addr} B)")
            break
        u_str = uuid_from_fip_bytes(u_raw)
        name = ATF_UUIDS.get(u_str, "VENDOR_OR_CUSTOM")
        blob = data[fip_off + off_addr : fip_off + off_addr + size]
        head_hex = blob[:8].hex()
        kind = ""
        if blob[:2] == b"\x30\x82":
            kind = "X.509 DER Certificate"
        elif blob[:3] == b"\x5d\x00\x00":
            kind = "LZMA compressed"
        elif blob[:2] == b"\x1f\x8b":
            kind = "GZIP compressed"
        print(f"  [{idx}] {u_str} ({name})")
        print(f"      rel_off=0x{off_addr:x} abs_off=0x{fip_off+off_addr:x} size=0x{size:x} ({size} B) head={head_hex} {kind}")
        entries.append((idx, u_str, name, fip_off + off_addr, size, blob, kind))
        idx += 1
    return entries


def inspect_der_cert(blob: bytes):
    # Extract readable PrintableString / UTF8String labels inside DER X.509 cert
    strs = re.findall(b"[ -~]{4,}", blob)
    return [s.decode("ascii", "replace") for s in strs]


def inspect_uboot(raw_bl33: bytes, out_dir: str):
    os.makedirs(out_dir, exist_ok=True)
    uboot = raw_bl33
    # Check if BL33 has a wrapper header before LZMA/GZIP or is raw AArch64 U-Boot
    for try_off in [0, 0x10, 0x20, 0x40]:
        chunk = raw_bl33[try_off:]
        if chunk[:2] == b"\x1f\x8b":
            uboot = gzip.decompress(chunk)
            print(f"Decompressed GZIP BL33 from +0x{try_off:x}: {len(uboot)} B")
            break
        if chunk[:3] == b"\x5d\x00\x00":
            try:
                uboot = lzma.decompress(chunk)
                print(f"Decompressed LZMA BL33 from +0x{try_off:x}: {len(uboot)} B")
                break
            except Exception:
                pass

    out_path = os.path.join(out_dir, "uboot_bl33.bin")
    with open(out_path, "wb") as f:
        f.write(uboot)
    print(f"\n=== BL33 U-Boot Payload ({len(uboot)} bytes -> {out_path}) ===")

    all_strs = [s.decode("ascii", "replace") for s in re.findall(b"[ -~]{4,}", uboot)]

    def show_matches(title, pattern):
        rx = re.compile(pattern, re.I)
        hits = []
        for s in all_strs:
            if rx.search(s) and s not in hits:
                hits.append(s)
        print(f"\n--- {title} ({len(hits)} matches) ---")
        for h in hits[:40]:
            print(" ", h)

    show_matches("U-Boot Version & Banner", r"^U-Boot 20|Realtek|Taurus|CA8277|RTL8277")
    show_matches("Autoboot / Prompt / Password Checks", r"autoboot|stopkey|delaykey|Hit any key|Press .* to stop|password|passphrase|locked|abortboot|cli_loop")
    show_matches("FIT / Image Signature / RSA Verification", r"Verifying Hash|fit_image|signature|rsa2048|rsa4096|sha256,rsa|required.*sig|Bad Data Hash|Checking Hash|authenticated|secure.?boot")
    show_matches("Custom Realtek Commands (upvmimg / upimgtar / otp)", r"upvmimg|upimgtar|spinand|otp|efuse|watchdog")


def main():
    mtd0_path = sys.argv[1]
    out_dir = sys.argv[2]
    data = open(mtd0_path, "rb").read()

    # Check pre-FIP region 0x0..0x40000
    print(f"=== Pre-FIP region 0x0..0x40000 ===")
    for blk in range(0, 0x40000, 0x8000):
        chunk = data[blk : blk + 0x8000]
        non_ff = sum(1 for b in chunk if b != 0xFF)
        s_hits = [s.decode("ascii", "replace") for s in re.findall(b"[ -~]{6,}", chunk) if any(k in s for k in [b"BL1", b"BL2", b"Built", b"OTP", b"ROTPK"])]
        print(f"  0x{blk:05x}..0x{blk+0x8000:05x}: non_FF={non_ff:6d} B  key_strings={s_hits[:4]}")

    e0 = parse_fip(data, 0x40000)
    e1 = parse_fip(data, 0x100000)
    print(f"\nFIP0 vs FIP1 identical? {data[0x40000:0x100000] == data[0x100000:0x1c0000]}")

    print("\n=== TBBR / DER Certificate Entries in FIP0 ===")
    bl33_blob = None
    for idx, u_str, name, abs_off, size, blob, kind in e0:
        if "CERT" in name or kind == "X.509 DER Certificate":
            print(f"  [{idx}] {name} ({size} B): strings={inspect_der_cert(blob)}")
        if "BL33" in name or (size > 0x30000 and bl33_blob is None and idx >= 1):
            if "BL33" in name:
                bl33_blob = blob

    if bl33_blob is None:
        # Fallback: largest entry in FIP0 is typically BL33 (U-Boot)
        largest = max(e0, key=lambda x: x[4])
        print(f"\nSelecting largest FIP entry [{largest[0]}] ({largest[2]}, {largest[4]} B) as BL33")
        bl33_blob = largest[5]

    inspect_uboot(bl33_blob, out_dir)


if __name__ == "__main__":
    main()
