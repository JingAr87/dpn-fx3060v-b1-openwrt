#!/usr/bin/env python3
"""Pull read-only DTB, dmesg, full nv getenv, and check nanddump/nc over SSH."""
import base64
import os
import pty
import select
import sys
import time

HOST = sys.argv[1]
USER = sys.argv[2]
CRED_FILE = sys.argv[3]
OUT_DIR = sys.argv[4]

with open(CRED_FILE, "r", encoding="utf-8") as f:
    CRED = f.read().strip()

CMDS = """
echo "=== BEGIN_DMESG ==="
dmesg
echo "=== END_DMESG ==="
echo "=== BEGIN_NV ==="
nv getenv
echo "=== END_NV ==="
echo "=== BEGIN_EXTRA ==="
ls -la /etc /var/config /lib/modules/5.10.70 2>/dev/null
cat /etc/version /etc/build* /proc/ca_ne/ni/port_status /proc/driver/cortina* 2>/dev/null
nanddump --help 2>&1 | head -n 25
nc --help 2>&1 | head -n 15
echo "=== BEGIN_FDT_HEX ==="
hexdump -ve '1/1 "%.2x"' /sys/firmware/fdt
echo ""
echo "=== END_FDT_HEX ==="
echo "=== ALL_EXTRA_DONE ==="
"""


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    cmd = [
        "ssh",
        "-o", "StrictHostKeyChecking=no",
        "-o", "UserKnownHostsFile=/dev/null",
        "-o", "HostKeyAlgorithms=+ssh-rsa",
        "-o", "PubkeyAcceptedAlgorithms=+ssh-rsa",
        "-o", "ConnectTimeout=5",
        f"{USER}@{HOST}",
    ]
    pid, fd = pty.fork()
    if pid == 0:
        os.execvp(cmd[0], cmd)

    buf = bytearray()
    stage = "login"
    deadline = time.time() + 45

    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.3)
        if r:
            try:
                chunk = os.read(fd, 16384)
                if not chunk:
                    break
                buf.extend(chunk)
            except OSError:
                break
            tail = bytes(buf[-128:]).lower()
            if stage == "login" and b"password:" in tail:
                os.write(fd, (CRED + "\n").encode())
                stage = "cli"
            elif stage == "cli" and b">" in bytes(buf[-32:]):
                os.write(fd, b"sh\n")
                stage = "sh"
            elif stage == "sh" and b"#" in bytes(buf[-32:]):
                os.write(fd, (CMDS + "\nexit\nexit\n").encode())
                stage = "run"
                deadline = time.time() + 40
            elif stage == "run" and b"=== ALL_EXTRA_DONE ===" in buf and b"Connection to" in bytes(buf[-128:]):
                break

    try:
        os.close(fd)
    except OSError:
        pass

    text = buf.decode("utf-8", errors="replace").replace("\r\n", "\n")
    with open(os.path.join(OUT_DIR, "extra_recon_raw.log"), "w", encoding="utf-8") as f:
        f.write(text)

    def extract_between(start_marker, end_marker):
        # Skip the echoed command line containing start_marker; take the second occurrence if echoed
        parts = text.split(start_marker + "\n")
        if len(parts) < 2:
            return ""
        body = parts[-1].split(end_marker)[0]
        # Strip trailing command echo line if present
        lines = [ln for ln in body.splitlines() if end_marker not in ln]
        return "\n".join(lines)

    dmesg_txt = extract_between("=== BEGIN_DMESG ===", "=== END_DMESG ===")
    with open(os.path.join(OUT_DIR, "dmesg.log"), "w", encoding="utf-8") as f:
        f.write(dmesg_txt + "\n")

    nv_txt = extract_between("=== BEGIN_NV ===", "=== END_NV ===")
    with open(os.path.join(OUT_DIR, "nv_getenv.txt"), "w", encoding="utf-8") as f:
        f.write(nv_txt + "\n")

    fdt_hex = extract_between("=== BEGIN_FDT_HEX ===", "=== END_FDT_HEX ===").strip()
    fdt_hex_clean = "".join(ch for ch in fdt_hex if ch in "0123456789abcdefABCDEF")
    if fdt_hex_clean.startswith("d00dfeed"):
        fdt_bytes = bytes.fromhex(fdt_hex_clean)
        with open(os.path.join(OUT_DIR, "stock_live.dtb"), "wb") as f:
            f.write(fdt_bytes)
        print(f"Saved stock_live.dtb: {len(fdt_bytes)} bytes (magic=0xd00dfeed OK)")
    else:
        print(f"WARNING: FDT magic mismatch, head={fdt_hex_clean[:32]}")

    print(f"dmesg lines: {len(dmesg_txt.splitlines())}, nv lines: {len(nv_txt.splitlines())}")


if __name__ == "__main__":
    main()
