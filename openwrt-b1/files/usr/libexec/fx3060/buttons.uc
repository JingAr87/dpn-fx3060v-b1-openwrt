#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// Bridge stock 5.10.70 gpio-keys (/dev/input/event0) to OpenWrt /etc/rc.button/*.
// Stock 5.10.70 lacks OpenWrt's kmod-gpio-button-hotplug netlink generator;
// this zero-CPU blocking reader translates EV_KEY events into the standard
// ACTION/BUTTON/SEEN environment expected by /etc/rc.button/{reset,wps,rfkill}.

'use strict';

import * as fs from 'fs';

const EV_KEY = 1;
const KEY_MAP = {
	[0x198]: 'reset',   // KEY_RESTART (btn,reset)
	[0x211]: 'wps',     // KEY_WPS_BUTTON (btn,wps)
	[0x0ee]: 'rfkill',  // KEY_WLAN (btn,wifi)
};

function find_evdev() {
	const dev = getenv('FX3060_BUTTON_DEV');
	if (dev)
		return dev;
	return '/dev/input/event0';
}

function u16le(s, off) {
	return ord(s, off) | (ord(s, off + 1) << 8);
}

function u32le(s, off) {
	return ord(s, off)
		| (ord(s, off + 1) << 8)
		| (ord(s, off + 2) << 16)
		| (ord(s, off + 3) << 24);
}

function dispatch(btn, action, seen) {
	const dir = getenv('FX3060_BUTTON_DIR') || '/etc/rc.button';
	const script = `${dir}/${btn}`;
	if (!fs.access(script, 'r'))
		return;
	const cmd = sprintf(
		'ACTION=%s BUTTON=%s SEEN=%d . %s',
		action, btn, seen, script
	);
	system(['/bin/sh', '-c', cmd]);
}

const devpath = find_evdev();
const self_pid = fs.readlink('/proc/self') || '0';
const pidfile = sprintf('/tmp/.fx3060-buttons-dd.%s.pid', self_pid);

function cleanup_dd() {
	const raw = fs.readfile(pidfile);
	fs.unlink(pidfile);
	if (raw) {
		const pid = trim(raw);
		if (match(pid, /^[0-9]+$/))
			system(['/bin/kill', pid]);
	}
}

signal('SIGTERM', () => { cleanup_dd(); exit(0); });
signal('SIGINT', () => { cleanup_dd(); exit(0); });

// musl stdio fread() uses a 1024-byte buffer (1024 % 24 != 0), which causes
// evdev_read() on /dev/input/event0 to return EINVAL. Stream exact 24-byte
// reads via dd bs=24 so reads block cleanly at 0% CPU, and record dd's PID
// so SIGTERM/SIGINT on service stop/restart terminates dd without orphaning it.
const fd = fs.popen(
	sprintf("sh -c 'echo $$ > \"$1\"; exec dd if=\"$2\" bs=24 2>/dev/null' _ '%s' '%s'", pidfile, devpath),
	'r'
);
if (!fd) {
	cleanup_dd();
	warn(`fx3060-buttons: cannot open ${devpath}\n`);
	exit(1);
}

const pressed_at = {};

// 64-bit Linux struct input_event (24 bytes):
//   0..7: tv_sec, 8..15: tv_usec, 16..17: type, 18..19: code, 20..23: value
while (true) {
	const buf = fd.read(24);
	if (!buf || length(buf) < 24)
		break;

	const type = u16le(buf, 16);
	if (type != EV_KEY)
		continue;

	const code = u16le(buf, 18);
	const btn = KEY_MAP[code];
	if (!btn)
		continue;

	const val = u32le(buf, 20);
	const sec = u32le(buf, 0);

	if (val == 1) {
		pressed_at[code] = sec;
		dispatch(btn, 'pressed', 0);
	} else if (val == 0) {
		const start = pressed_at[code];
		const seen = (start != null && sec >= start) ? (sec - start) : 0;
		delete pressed_at[code];
		dispatch(btn, 'released', seen);
	}
}
cleanup_dd();
