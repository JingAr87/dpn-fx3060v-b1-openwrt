#!/usr/bin/env python3
"""Collect read-only Linux hardware & partition diagnostics via interactive SSH session."""
import os
import pty
import select
import sys
import time

HOST = sys.argv[1]
USER = sys.argv[2]
CRED_FILE = sys.argv[3]

with open(CRED_FILE, "r", encoding="utf-8") as f:
    CRED = f.read().strip()

RECON_CMDS = """
echo "=== BASIC_ID ==="
id
uname -a
cat /proc/version
cat /proc/cmdline
echo "=== DT_MODEL ==="
cat /proc/device-tree/model 2>/dev/null; echo ""
tr '\\0' ' ' < /proc/device-tree/compatible 2>/dev/null; echo ""
echo "=== CPU_MEM ==="
cat /proc/cpuinfo
head -n 10 /proc/meminfo
echo "=== MTD_UBI_MOUNT ==="
cat /proc/mtd
cat /proc/partitions
mount
df -h
ubinfo -a 2>/dev/null
echo "=== FDT_CHECK ==="
ls -la /sys/firmware /sys/firmware/fdt 2>/dev/null
echo "=== PCIE_DEVICES ==="
for d in /sys/bus/pci/devices/*; do
  [ -e "$d/vendor" ] && echo "$(basename $d) vendor=$(cat $d/vendor) device=$(cat $d/device) class=$(cat $d/class)"
done
echo "=== LSMOD ==="
lsmod
echo "=== NET_LINKS ==="
ip -br link 2>/dev/null || ifconfig -a
echo "=== BOOT_ENV_TOOLS ==="
which fw_printenv nv flash nanddump mtd dd tar gzip sha256sum md5sum nc tftp
nv getenv 2>/dev/null | grep -E "sw_|boot|img|commit|active|ver|mac|serial"
fw_printenv 2>/dev/null | head -n 40
echo "=== RECON_DONE ==="
"""


def run_session():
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
    stage = "wait_login"
    deadline = time.time() + 30

    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.3)
        if r:
            try:
                chunk = os.read(fd, 8192)
                if not chunk:
                    break
                buf.extend(chunk)
            except OSError:
                break

            tail = bytes(buf[-256:]).lower()
            if stage == "wait_login" and b"password:" in tail:
                os.write(fd, (CRED + "\n").encode())
                stage = "wait_cli"
            elif stage == "wait_cli" and b">" in bytes(buf[-32:]):
                os.write(fd, b"show ?\nsh\n")
                stage = "wait_sh"
                time.sleep(0.5)
            elif stage == "wait_sh":
                # Check if sh asks for password or drops straight to # / $
                if b"password" in tail:
                    print("NOTE: 'sh' prompted for a password!")
                    os.write(fd, (CRED + "\n").encode())
                    stage = "wait_sh_after_pw"
                elif any(p in bytes(buf[-64:]) for p in [b"#", b"$"]):
                    os.write(fd, (RECON_CMDS + "\nexit\nexit\n").encode())
                    stage = "collecting"
                    deadline = time.time() + 20
            elif stage == "wait_sh_after_pw":
                if any(p in bytes(buf[-64:]) for p in [b"#", b"$"]):
                    os.write(fd, (RECON_CMDS + "\nexit\nexit\n").encode())
                    stage = "collecting"
                    deadline = time.time() + 20
                elif b">" in bytes(buf[-32:]):
                    os.write(fd, b"show version\nshow device\ndebug ?\nexit\n")
                    stage = "done"
                    deadline = time.time() + 4

            if b"=== RECON_DONE ===" in buf and b"Connection to" in bytes(buf[-128:]):
                break

    try:
        os.close(fd)
    except OSError:
        pass

    sys.stdout.write(buf.decode("utf-8", errors="replace"))


if __name__ == "__main__":
    run_session()
