#!/usr/bin/env python3
"""Minimal dependency-free Flattened Device Tree (.dtb) -> Device Tree Source (.dts) decompiler."""
import struct
import sys

FDT_BEGIN_NODE = 1
FDT_END_NODE = 2
FDT_PROP = 3
FDT_NOP = 4
FDT_END = 9


def is_printable_str_list(data: bytes) -> bool:
    if not data or data[-1] != 0:
        return False
    parts = data[:-1].split(b"\x00")
    if any(len(p) == 0 for p in parts) and len(parts) > 1:
        return False
    for b in data[:-1]:
        if b == 0:
            continue
        if not (32 <= b <= 126 or b in (9, 10)):
            return False
    return len(data) > 1


def format_prop_val(name: str, data: bytes) -> str:
    if len(data) == 0:
        return ""
    if is_printable_str_list(data) and name not in ("reg", "ranges", "interrupts", "clocks", "gpios", "phandle", "linux,phandle"):
        parts = [p.decode("ascii", errors="replace").replace('"', '\\"') for p in data[:-1].split(b"\x00")]
        return " = " + ", ".join(f'"{p}"' for p in parts)
    if len(data) % 4 == 0:
        cells = struct.unpack(f">{len(data)//4}I", data)
        return " = <" + " ".join(f"0x{c:x}" for c in cells) + ">"
    return " = [" + " ".join(f"{b:02x}" for b in data) + "]"


def decompile_dtb(dtb_bytes: bytes) -> str:
    magic, totalsize, off_struct, off_strings, off_rsvmap, version, last_comp_ver, boot_cpuid, size_strings, size_struct = struct.unpack(
        ">10I", dtb_bytes[:40]
    )
    if magic != 0xD00DFEED:
        raise ValueError(f"Bad FDT magic: 0x{magic:08x}")

    lines = [
        "/dts-v1/;",
        f"// totalsize=0x{totalsize:x}, version={version}, boot_cpuid=0x{boot_cpuid:x}",
        "",
    ]

    def get_str(soff: int) -> str:
        end = dtb_bytes.find(b"\x00", off_strings + soff)
        return dtb_bytes[off_strings + soff : end].decode("ascii", errors="replace")

    pos = off_struct
    indent = 0
    while pos < off_struct + size_struct:
        (token,) = struct.unpack(">I", dtb_bytes[pos : pos + 4])
        pos += 4
        if token == FDT_BEGIN_NODE:
            end = dtb_bytes.find(b"\x00", pos)
            name = dtb_bytes[pos:end].decode("ascii", errors="replace")
            pos = (end + 4) & ~3
            node_name = "/" if (indent == 0 and name == "") else name
            lines.append("\t" * indent + f"{node_name} {{")
            indent += 1
        elif token == FDT_END_NODE:
            indent -= 1
            lines.append("\t" * indent + "};")
        elif token == FDT_PROP:
            plen, nameoff = struct.unpack(">II", dtb_bytes[pos : pos + 8])
            pos += 8
            pdata = dtb_bytes[pos : pos + plen]
            pos = (pos + plen + 3) & ~3
            pname = get_str(nameoff)
            lines.append("\t" * indent + f"{pname}{format_prop_val(pname, pdata)};")
        elif token == FDT_NOP:
            continue
        elif token == FDT_END:
            break
        else:
            raise ValueError(f"Unknown FDT token {token} at 0x{pos-4:x}")

    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    raw = open(sys.argv[1], "rb").read()
    # If inside an aligned partition (e.g. ubi_DTB0), strip trailing padding using totalsize
    magic, totalsize = struct.unpack(">II", raw[:8])
    if magic != 0xD00DFEED:
        idx = raw.find(b"\xd0\x0d\xfe\xed")
        if idx < 0:
            raise SystemExit("No FDT magic found in file")
        raw = raw[idx:]
        magic, totalsize = struct.unpack(">II", raw[:8])
    dts = decompile_dtb(raw[:totalsize])
    open(sys.argv[2], "w", encoding="utf-8").write(dts)
    print(f"Decompiled {sys.argv[1]} ({totalsize} B) -> {sys.argv[2]} ({len(dts.splitlines())} lines)")
