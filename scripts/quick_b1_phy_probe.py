#!/usr/bin/env python3
"""Quick non-OMCI B1 port/PHY/sysfs probe + cleanup of /tmp on router."""
import os, pty, select, sys, time

HOST, USER, CRED_FILE, OUT_FILE = sys.argv[1:5]
CRED = open(CRED_FILE).read().strip()

CMDS = """
stty -echo 2>/dev/null
echo "=== BEGIN_B1_PROBE ==="
echo "--- PORT STATUS ---"
diag rt_port get status port all
echo "--- PHY IDS (ports 0..7) ---"
for p in 0 1 2 3 4 5 6 7; do
  r2=$(diag rt_port get phy-reg port $p page 0 register 2 2>&1 | tr '\\n' ' ')
  r3=$(diag rt_port get phy-reg port $p page 0 register 3 2>&1 | tr '\\n' ' ')
  echo "port $p: reg2=[$r2] | reg3=[$r3]"
done
echo "--- NET SPEED & BRIDGE ---"
for i in /sys/class/net/*; do echo "$(basename $i): speed=$(cat $i/speed 2>/dev/null) oper=$(cat $i/operstate 2>/dev/null) mac=$(cat $i/address 2>/dev/null)"; done
brctl show
echo "--- MTD SYSFS OFFSETS ---"
for m in /sys/class/mtd/mtd[0-9]*; do
  echo "$(basename $m): name=$(cat $m/name 2>/dev/null) offset=$(cat $m/offset 2>/dev/null) size=$(cat $m/size 2>/dev/null) erasesize=$(cat $m/erasesize 2>/dev/null) oobsize=$(cat $m/oobsize 2>/dev/null)"
done
echo "--- WATCHDOG & VOIP &PON ---"
ls -la /dev/watchdog* /dev/ubi* 2>/dev/null
flash get_def HW_HWVER PON_VENDOR_ID GPON_ONU_MODEL DEVICE_NAME 2>/dev/null
cat /tmp/nijika-probe.txt 2>/dev/null | head -n 140
rm -f /tmp/probe.sh /tmp/nijika-probe.txt
echo "=== END_B1_PROBE ==="
exit
exit
"""

cmd = ["ssh", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
       "-o", "HostKeyAlgorithms=+ssh-rsa", "-o", "PubkeyAcceptedAlgorithms=+ssh-rsa",
       f"{USER}@{HOST}"]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)

buf = bytearray()
stage = 0
end = time.time() + 25
while time.time() < end:
    r, _, _ = select.select([fd], [], [], 0.25)
    if r:
        try:
            c = os.read(fd, 16384)
            if not c: break
            buf.extend(c)
        except OSError:
            break
        if stage == 0 and b"password:" in bytes(buf[-128:]).lower():
            os.write(fd, (CRED + "\n").encode()); stage = 1
        elif stage == 1 and b">" in bytes(buf[-32:]):
            os.write(fd, b"sh\n"); stage = 2
        elif stage == 2 and b"#" in bytes(buf[-32:]):
            os.write(fd, CMDS.encode()); stage = 3
        elif stage == 3 and b"=== END_B1_PROBE ===" in buf:
            break
try: os.close(fd)
except OSError: pass

txt = buf.decode("utf-8", "replace").replace("\r\n", "\n")
open(OUT_FILE, "w").write(txt)
print(txt[txt.find("=== BEGIN_B1_PROBE ==="):])
