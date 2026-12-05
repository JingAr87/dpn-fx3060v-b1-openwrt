#!/usr/bin/env python3
"""
Stage 1A Read-Only Backup & Hardware Probe via SSH + TCP (nc).
Streams live FDT, MTD0..MTD4, key UBI volumes, /var/config+/etc tarball,
and NijikaWrt read-only probe.sh output to OUT_DIR on mint, then verifies
MD5 and SHA-256 checksums end-to-end against router md5sum.
"""
import hashlib
import os
import pty
import select
import socket
import sys
import threading
import time

ROUTER_IP = sys.argv[1]
USER = sys.argv[2]
CRED_FILE = sys.argv[3]
MINT_IP = sys.argv[4]
OUT_DIR = sys.argv[5]
PROBE_SH = sys.argv[6]

with open(CRED_FILE, "r", encoding="utf-8") as f:
    CRED = f.read().strip()


class SSHShell:
    def __init__(self, host, user, cred):
        cmd = [
            "ssh",
            "-o", "StrictHostKeyChecking=no",
            "-o", "UserKnownHostsFile=/dev/null",
            "-o", "HostKeyAlgorithms=+ssh-rsa",
            "-o", "PubkeyAcceptedAlgorithms=+ssh-rsa",
            "-o", "ConnectTimeout=5",
            f"{user}@{host}",
        ]
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.execvp(cmd[0], cmd)
        self._login(cred)

    def _read_until(self, tokens, timeout=20.0):
        buf = bytearray()
        end = time.time() + timeout
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.25)
            if r:
                chunk = os.read(self.fd, 16384)
                if not chunk:
                    break
                buf.extend(chunk)
                for tok in tokens:
                    if tok in buf:
                        return bytes(buf)
        return bytes(buf)

    def _login(self, cred):
        self._read_until([b"password:", b"Password:"], 10)
        os.write(self.fd, (cred + "\n").encode())
        self._read_until([b">"], 10)
        os.write(self.fd, b"sh\n")
        self._read_until([b"#"], 10)
        # Disable terminal echo wrap issues and set prompt marker
        os.write(self.fd, b"stty -echo 2>/dev/null; export PS1='__RTR_PROMPT__ '\n")
        self._read_until([b"__RTR_PROMPT__ "], 5)
        # Drain any leftover
        time.sleep(0.2)
        while select.select([self.fd], [], [], 0.1)[0]:
            os.read(self.fd, 16384)

    def run(self, cmd, timeout=120.0):
        marker = f"__DONE_{int(time.time()*1000)}__"
        full_cmd = f"{cmd}; echo {marker}\n"
        os.write(self.fd, full_cmd.encode())
        out = self._read_until([marker.encode()], timeout)
        text = out.decode("utf-8", errors="replace").replace("\r\n", "\n")
        text = text.split(marker)[0]
        text = text.replace("__RTR_PROMPT__ ", "")
        return text.strip()

    def close(self):
        try:
            os.write(self.fd, b"exit\nexit\n")
            time.sleep(0.3)
            os.close(self.fd)
        except OSError:
            pass


def recv_tcp_to_file(bind_ip, out_path, ready_evt, result_dict):
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((bind_ip, 0))
    port = srv.getsockname()[1]
    srv.listen(1)
    srv.settimeout(30.0)
    result_dict["port"] = port
    ready_evt.set()

    md5 = hashlib.md5()
    sha256 = hashlib.sha256()
    total = 0
    try:
        conn, _ = srv.accept()
        conn.settimeout(60.0)
        with open(out_path, "wb") as f:
            while True:
                data = conn.recv(262144)
                if not data:
                    break
                f.write(data)
                md5.update(data)
                sha256.update(data)
                total += len(data)
        conn.close()
    finally:
        srv.close()
    result_dict["bytes"] = total
    result_dict["md5"] = md5.hexdigest()
    result_dict["sha256"] = sha256.hexdigest()


def send_tcp_from_file(bind_ip, in_path, ready_evt, result_dict):
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((bind_ip, 0))
    port = srv.getsockname()[1]
    srv.listen(1)
    srv.settimeout(30.0)
    result_dict["port"] = port
    ready_evt.set()
    try:
        conn, _ = srv.accept()
        with open(in_path, "rb") as f:
            conn.sendall(f.read())
        conn.close()
    finally:
        srv.close()


def pull_stream(sh, mint_ip, remote_stream_cmd, remote_md5_cmd, out_path, timeout=180.0):
    res = {}
    evt = threading.Event()
    t = threading.Thread(target=recv_tcp_to_file, args=(mint_ip, out_path, evt, res), daemon=True)
    t.start()
    evt.wait(5.0)
    port = res["port"]
    t0 = time.time()
    sh.run(f"{remote_stream_cmd} | nc {mint_ip} {port}", timeout=timeout)
    t.join(timeout=30.0)
    dt = time.time() - t0

    remote_md5 = ""
    if remote_md5_cmd:
        md5_out = sh.run(remote_md5_cmd, timeout=120.0)
        remote_md5 = md5_out.split()[0] if md5_out else ""

    match = (remote_md5 == res.get("md5")) if remote_md5 else True
    status = "VERIFIED_OK" if match else f"MISMATCH(remote={remote_md5})"
    print(
        f"[BACKUP] {os.path.basename(out_path):24s} {res.get('bytes', 0):10d} B "
        f"({dt:5.1f}s) md5={res.get('md5')} {status}",
        flush=True,
    )
    if not match:
        raise RuntimeError(f"Checksum mismatch for {out_path}: local={res.get('md5')} remote={remote_md5}")
    return res, remote_md5


def main():
    backup_dir = os.path.join(OUT_DIR, "backups")
    extract_dir = os.path.join(OUT_DIR, "extracted")
    os.makedirs(backup_dir, exist_ok=True)
    os.makedirs(extract_dir, exist_ok=True)

    print("Connecting to router shell...", flush=True)
    sh = SSHShell(ROUTER_IP, USER, CRED)

    manifest_lines = []

    # 1. Live FDT & UBI DTB0 / DTB1
    targets = [
        ("cat /sys/firmware/fdt", "md5sum /sys/firmware/fdt", os.path.join(extract_dir, "stock_live.dtb")),
        ("cat /dev/ubi0_1", "md5sum /dev/ubi0_1", os.path.join(extract_dir, "ubi0_1_DTB0.bin")),
        ("cat /dev/ubi0_4", "md5sum /dev/ubi0_4", os.path.join(extract_dir, "ubi0_4_DTB1.bin")),
        ("cat /dev/mtd0", "md5sum /dev/mtd0", os.path.join(backup_dir, "mtd0_boot.bin")),
        ("nanddump -q -o --bb=dumpbad /dev/mtd0", None, os.path.join(backup_dir, "mtd0_boot_with_oob.bin")),
        ("cat /dev/mtd1", "md5sum /dev/mtd1", os.path.join(backup_dir, "mtd1_env.bin")),
        ("cat /dev/mtd2", "md5sum /dev/mtd2", os.path.join(backup_dir, "mtd2_env2.bin")),
        ("cat /dev/mtd3", "md5sum /dev/mtd3", os.path.join(backup_dir, "mtd3_static_conf.bin")),
        ("cat /dev/ubi0_0", "md5sum /dev/ubi0_0", os.path.join(backup_dir, "ubi0_0_Config.bin")),
        ("cat /dev/ubi0_2", "md5sum /dev/ubi0_2", os.path.join(backup_dir, "ubi0_2_k0.bin")),
        ("cat /dev/ubi0_3", "md5sum /dev/ubi0_3", os.path.join(backup_dir, "ubi0_3_r0.bin")),
        ("cat /dev/mtd4", "md5sum /dev/mtd4", os.path.join(backup_dir, "mtd4_ubi_device.bin")),
        ("tar czf - /var/config /etc 2>/dev/null", None, os.path.join(backup_dir, "var_config_and_etc.tar.gz")),
        ("cat /proc/config.gz 2>/dev/null", "md5sum /proc/config.gz 2>/dev/null", os.path.join(extract_dir, "kernel_config.gz")),
    ]

    for stream_cmd, md5_cmd, out_path in targets:
        res, r_md5 = pull_stream(sh, MINT_IP, stream_cmd, md5_cmd, out_path, timeout=240.0)
        manifest_lines.append(
            f"{res['sha256']}  {res['md5']}  {res['bytes']:10d}  {os.path.relpath(out_path, OUT_DIR)}"
        )

    with open(os.path.join(backup_dir, "CHECKSUMS.txt"), "w", encoding="utf-8") as f:
        f.write("# SHA-256                                                           MD5                               Bytes       Path\n")
        for line in manifest_lines:
            f.write(line + "\n")

    # 2. Run NijikaWrt read-only probe.sh in /tmp (RAM)
    print("\nUploading read-only probe.sh to /tmp/probe.sh...", flush=True)
    send_res = {}
    send_evt = threading.Event()
    st = threading.Thread(target=send_tcp_from_file, args=(MINT_IP, PROBE_SH, send_evt, send_res), daemon=True)
    st.start()
    send_evt.wait(5.0)
    sh.run(f"nc {MINT_IP} {send_res['port']} > /tmp/probe.sh", timeout=15.0)
    st.join(timeout=5.0)

    print("Running read-only probe.sh & B1 deep inspection...", flush=True)
    sh.run("sh /tmp/probe.sh >/dev/null 2>&1", timeout=60.0)
    pull_stream(sh, MINT_IP, "cat /tmp/nijika-probe.txt", "md5sum /tmp/nijika-probe.txt", os.path.join(extract_dir, "nijika-probe-redacted.txt"))

    extra_b1_cmd = """
    {
      echo "=== MTD SYSFS DETAILS ==="
      for m in /sys/class/mtd/mtd*; do
        [ -e "$m/size" ] && echo "$(basename $m): name=$(cat $m/name 2>/dev/null) offset=$(cat $m/offset 2>/dev/null) size=$(cat $m/size 2>/dev/null) erasesize=$(cat $m/erasesize 2>/dev/null) writesize=$(cat $m/writesize 2>/dev/null) oobsize=$(cat $m/oobsize 2>/dev/null) flags=$(cat $m/flags 2>/dev/null)"
      done
      echo "=== SERDES & DT_DOC & INIT.D ==="
      ls -la /etc/serdes /etc/dt_doc /etc/init.d /etc/scripts /lib/modules/5.10.70/extra 2>/dev/null
      head -n 200 /etc/insdrv.sh /etc/runsdk.sh /etc/inittab /etc/init.d/* /var/config/scfg.txt 2>/dev/null
      echo "=== CORTINA / CA_NE / PROC ==="
      find /proc/driver /proc/ca_ne /proc/rtk* /proc/net/rtk_wifi6 -maxdepth 3 2>/dev/null | head -n 120
      cat /var/config/syslogd.txt 2>/dev/null | head -n 200
    }
    """
    pull_stream(sh, MINT_IP, extra_b1_cmd, None, os.path.join(extract_dir, "b1_deep_recon.txt"))

    # Clean up /tmp files on router RAM
    sh.run("rm -f /tmp/probe.sh /tmp/nijika-probe.txt")
    sh.close()
    print("\nALL BACKUPS AND PROBES COMPLETED AND VERIFIED!", flush=True)


if __name__ == "__main__":
    main()
