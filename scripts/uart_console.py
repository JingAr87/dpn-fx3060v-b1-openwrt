#!/usr/bin/env python3
"""
Interactive shared UART console client for uart_mux.py.
Run `uart` on mint (or `ssh -t mint uart`).
- Shows recent /tmp/uart_live.log history, then attaches bidirectional console
- Multiple terminals + agent can attach simultaneously!
- Press Ctrl+] to detach cleanly (logger stays running in background).
"""
import os
import select
import socket
import sys
import termios
import tty

SOCK_PATH = "/tmp/uart_mux.sock"
LIVE_LOG = "/tmp/uart_live.log"


def main():
    if "--send" in sys.argv:
        # Non-interactive helper: uart --send "string"
        idx = sys.argv.index("--send")
        payload = sys.argv[idx + 1].encode("utf-8").decode("unicode_escape").encode("latin1")
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.connect(SOCK_PATH)
        s.sendall(payload)
        s.close()
        return

    print("=== DPN-FX3060V Shared Live UART Console (115200 8N1) ===")
    print("=== Both you and Antigravity see & share this feed live. Press Ctrl+] to detach. ===\n")

    if os.path.exists(LIVE_LOG):
        with open(LIVE_LOG, "rb") as f:
            f.seek(0, os.SEEK_END)
            sz = f.tell()
            f.seek(max(0, sz - 4096))
            sys.stdout.buffer.write(f.read())
            sys.stdout.buffer.flush()

    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(SOCK_PATH)

    stdin_fd = sys.stdin.fileno()
    is_tty = os.isatty(stdin_fd)
    old_tty = termios.tcgetattr(stdin_fd) if is_tty else None

    try:
        if is_tty:
            tty.setraw(stdin_fd)
        while True:
            rlist = [s, stdin_fd] if is_tty else [s]
            r, _, _ = select.select(rlist, [], [])
            if s in r:
                data = s.recv(4096)
                if not data:
                    break
                sys.stdout.buffer.write(data)
                sys.stdout.buffer.flush()
            if is_tty and stdin_fd in r:
                ch = os.read(stdin_fd, 64)
                if not ch or b"\x1d" in ch:  # Ctrl+] (0x1d) detaches
                    break
                s.sendall(ch)
    finally:
        if old_tty is not None:
            termios.tcsetattr(stdin_fd, termios.TCSADRAIN, old_tty)
        s.close()
        print("\r\n[Detached from shared UART console — background logger still active]\r\n")


if __name__ == "__main__":
    main()
