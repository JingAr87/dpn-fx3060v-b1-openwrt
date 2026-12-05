#!/bin/bash
set -e
sudo usermod -aG dialout "$USER"
sudo chmod 666 /dev/ttyUSB0
echo 'SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", MODE="0666"' | sudo tee /etc/udev/rules.d/99-ch340-uart.rules >/dev/null
sudo udevadm control --reload-rules

sudo install -m 755 /tmp/uart_mux.py /usr/local/bin/uart-mux
sudo install -m 755 /tmp/uart_console.py /usr/local/bin/uart

if [ -f /tmp/uart_mux.pid ]; then
    kill "$(cat /tmp/uart_mux.pid)" 2>/dev/null || true
    sleep 0.5
fi
rm -f /tmp/uart_live.log

nohup /usr/local/bin/uart-mux /dev/ttyUSB0 /tmp/uart_live.log "${UART_ARCHIVE_DIR:-/tmp/uart_logs}" >/tmp/uart_mux_daemon.err 2>&1 </dev/null &
sleep 1

echo "=== DAEMON_STATUS ==="
ps -p "$(cat /tmp/uart_mux.pid)" -o pid,user,cmd
cat /tmp/uart_live.log

# Also open a live interactive terminal window directly on mint's desktop
DISPLAY=:0 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
    gnome-terminal --title="DPN-FX3060V Shared Live UART (115200 8N1)" -- /usr/local/bin/uart >/dev/null 2>&1 &
sleep 1
echo "=== ATTACHED_CLIENTS ==="
pgrep -af "/usr/local/bin/uart"
