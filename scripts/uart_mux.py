#!/usr/bin/env python3
"""
Shared UART Multiplexer & Dual Logger (115200 8N1, stdlib-only).
- Opens /dev/ttyUSB0 (auto-reconnects if unplugged/replugged)
- Logs raw bytes unbuffered to /tmp/uart_live.log AND an archive file
- Exposes /tmp/uart_mux.sock so multiple interactive clients (user + agent)
  can view and send keystrokes simultaneously without locking /dev/ttyUSB0.
"""
import errno
import fcntl
import os
import select
import signal
import socket
import sys
import termios
import time

DEV_PATH = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyUSB0"
LIVE_LOG = sys.argv[2] if len(sys.argv) > 2 else "/tmp/uart_live.log"
ARCHIVE_DIR = sys.argv[3] if len(sys.argv) > 3 else "/tmp/uart_logs"
SOCK_PATH = "/tmp/uart_mux.sock"
PID_PATH = "/tmp/uart_mux.pid"


def open_serial_115200(path: str) -> int:
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    attrs = termios.tcgetattr(fd)
    # iflag, oflag, cflag, lflag, ispeed, ospeed, cc
    attrs[0] = termios.IGNPAR  # ignore parity errors, no IXON/IXOFF/ICRNL
    attrs[1] = 0               # raw output
    attrs[2] = (
        termios.CS8
        | termios.CREAD
        | termios.CLOCAL
        | termios.B115200
    ) & ~termios.CRTSCTS       # 8N1, no HW flow control
    attrs[3] = 0               # non-canonical raw mode, no echo
    attrs[4] = termios.B115200
    attrs[5] = termios.B115200
    attrs[6][termios.VMIN] = 0
    attrs[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    termios.tcflush(fd, termios.TCIOFLUSH)
    return fd


def main():
    os.makedirs(os.path.dirname(LIVE_LOG), exist_ok=True)
    os.makedirs(ARCHIVE_DIR, exist_ok=True)

    if os.path.exists(SOCK_PATH):
        try:
            os.unlink(SOCK_PATH)
        except OSError:
            pass

    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(SOCK_PATH)
    os.chmod(SOCK_PATH, 0o666)
    srv.listen(8)
    srv.setblocking(False)

    ts = time.strftime("%Y%m%d_%H%M%S")
    archive_path = os.path.join(ARCHIVE_DIR, f"uart_{ts}.log")

    live_f = open(LIVE_LOG, "ab", buffering=0)
    arch_f = open(archive_path, "ab", buffering=0)

    with open(PID_PATH, "w", encoding="utf-8") as pf:
        pf.write(str(os.getpid()) + "\n")

    banner = (
        f"\r\n[uart_mux] Started {time.strftime('%Y-%m-%d %H:%M:%S %z')} | "
        f"dev={DEV_PATH} (115200 8N1)\r\n"
        f"[uart_mux] Live log: {LIVE_LOG}\r\n"
        f"[uart_mux] Archive : {archive_path}\r\n"
    ).encode()
    live_f.write(banner)
    arch_f.write(banner)

    clients = []
    ser_fd = None
    last_open_warn = 0.0
    running = True

    def handle_sig(_sig, _frm):
        nonlocal running
        running = False

    signal.signal(signal.SIGTERM, handle_sig)
    signal.signal(signal.SIGINT, handle_sig)

    def broadcast(msg: bytes):
        live_f.write(msg)
        arch_f.write(msg)
        dead = []
        for c in clients:
            try:
                c.sendall(msg)
            except OSError:
                dead.append(c)
        for c in dead:
            clients.remove(c)
            try:
                c.close()
            except OSError:
                pass

    while running:
        if ser_fd is None:
            try:
                ser_fd = open_serial_115200(DEV_PATH)
                broadcast(f"\r\n[uart_mux] Connected to {DEV_PATH} @ 115200 8N1\r\n".encode())
            except OSError as e:
                now = time.time()
                if now - last_open_warn > 10.0:
                    broadcast(f"\r\n[uart_mux] Waiting for {DEV_PATH} ({e.strerror})...\r\n".encode())
                    last_open_warn = now

        rlist = [srv] + clients + ([ser_fd] if ser_fd is not None else [])
        try:
            readable, _, _ = select.select(rlist, [], [], 1.0)
        except (OSError, ValueError):
            continue

        for r in readable:
            if r is srv:
                try:
                    conn, _ = srv.accept()
                    conn.setblocking(False)
                    clients.append(conn)
                except OSError:
                    pass
            elif r is ser_fd:
                try:
                    data = os.read(ser_fd, 4096)
                    if not data:
                        raise OSError(errno.EIO, "EOF on serial device")
                    broadcast(data)
                except OSError as e:
                    if e.errno not in (errno.EAGAIN, errno.EWOULDBLOCK):
                        try:
                            os.close(ser_fd)
                        except OSError:
                            pass
                        ser_fd = None
                        broadcast(f"\r\n[uart_mux] Serial disconnected ({e.strerror}), will retry...\r\n".encode())
            else:
                # Data typed by an interactive client -> forward to UART TX
                try:
                    tx = r.recv(1024)
                    if not tx:
                        clients.remove(r)
                        r.close()
                    elif ser_fd is not None:
                        os.write(ser_fd, tx)
                except OSError:
                    if r in clients:
                        clients.remove(r)
                    try:
                        r.close()
                    except OSError:
                        pass

    if ser_fd is not None:
        os.close(ser_fd)
    for c in clients:
        c.close()
    srv.close()
    live_f.close()
    arch_f.close()
    for p in (SOCK_PATH, PID_PATH):
        try:
            os.unlink(p)
        except OSError:
            pass


if __name__ == "__main__":
    main()
