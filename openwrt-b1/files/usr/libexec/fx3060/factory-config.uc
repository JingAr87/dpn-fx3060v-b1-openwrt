#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// Decode D-Link DPN-FX3060V (B1) factory hardware settings from
// /config/config_hs.xml (XOR key "tmcomtec") without configd.
//
// Usage:
//   factory-config.uc macs [path]                 Print shell assignments for MACs, country, eFEM
//   factory-config.uc rfcal <wlan0|wlan1> [path]  Print iwpriv flash_set key=val pairs
//   factory-config.uc gpon [path]                 Print shell assignments for factory GPON SN/vendor/polarity

import { open } from 'fs';

const XOR_KEY = [ 0x74, 0x6d, 0x63, 0x6f, 0x6d, 0x74, 0x65, 0x63 ]; // "tmcomtec"
const DEFAULT_XML = '/config/config_hs.xml';
const FALLBACK_MAC = '023060b10000';

function decode_xml(path) {
	let f = open(path, 'r');
	if (!f)
		return null;
	let raw = f.read('all');
	f.close();
	if (!raw || length(raw) == 0)
		return null;

	// Already plaintext XML?
	if (substr(raw, 0, 1) == '<')
		return raw;

	let out = [];
	let n = length(raw);
	let klen = length(XOR_KEY);
	for (let i = 0; i < n; i++)
		push(out, chr(ord(raw, i) ^ XOR_KEY[i % klen]));

	let text = join('', out);
	if (index(text, '<Config_Information_File') < 0)
		return null;
	return text;
}

function parse_values(xml) {
	let vals = {};
	if (!xml)
		return vals;
	for (let line in split(xml, '\n')) {
		let m = match(line, /<Value\s+Name="([^"]+)"\s+Value="([^"]*)"/);
		if (m)
			vals[m[1]] = m[2];
	}
	return vals;
}

function normalize_mac_hex(s) {
	if (!s)
		return null;
	let h = lc(replace(s, /[^0-9a-fA-F]/g, ''));
	if (length(h) != 12)
		return null;
	if (h == '000000000000' || h == 'ffffffffffff')
		return null;
	// Reject multicast bit (bit 0 of first octet)
	if ((hex(substr(h, 0, 2)) & 1) != 0)
		return null;
	return h;
}

function mac_add(hex12, offset) {
	let oui = substr(hex12, 0, 6);
	let nic = (hex(substr(hex12, 6, 6)) + offset) & 0xffffff;
	let full = sprintf('%s%06x', oui, nic);
	return sprintf('%s:%s:%s:%s:%s:%s',
		substr(full, 0, 2), substr(full, 2, 2), substr(full, 4, 2),
		substr(full, 6, 2), substr(full, 8, 2), substr(full, 10, 2));
}

function clean_uint(s, def) {
	if (!s || !match(s, /^[0-9]+$/))
		return def;
	return s;
}

function clean_country(s) {
	if (!s || !match(s, /^[A-Z0-9]{2}$/))
		return '00';
	return s;
}

function strip_hex_commas(s) {
	if (!s)
		return null;
	let h = lc(replace(s, /,/g, ''));
	if (length(h) == 0 || !match(h, /^[0-9a-f]+$/))
		return null;
	return h;
}

function cmd_macs(vals) {
	let base = normalize_mac_hex(vals.ELAN_MAC_ADDR) || FALLBACK_MAC;
	let country = clean_country(vals.HW_WLAN0_COUNTRYSTR || vals.HW_WLAN1_COUNTRYSTR);
	let fem0 = clean_uint(vals.HW_WLAN0_FEM_TYPE, '238');
	let fem1 = clean_uint(vals.HW_WLAN1_FEM_TYPE, '238');

	// D-Link B1 factory MAC allocation (16-MAC block per unit):
	//   +0  : eth0 / eth0.3..eth0.5 / br-lan
	//   +1  : wlan0 (5 GHz, +2..+6 VAPs)
	//   +7  : wlan1 (2.4 GHz, +8..+12 VAPs)
	//   +15 : eth0.2 (2.5GbE WAN; distinct even if later bridged into br-lan)
	printf("FACTORY_MAC_BASE='%s'\n", mac_add(base, 0));
	printf("FACTORY_MAC_LAN='%s'\n", mac_add(base, 0));
	printf("FACTORY_MAC_WAN='%s'\n", mac_add(base, 15));
	printf("FACTORY_MAC_WLAN0='%s'\n", mac_add(base, 1));
	printf("FACTORY_MAC_WLAN1='%s'\n", mac_add(base, 7));
	printf("FACTORY_COUNTRY='%s'\n", country);
	printf("FACTORY_FEM0='%s'\n", fem0);
	printf("FACTORY_FEM1='%s'\n", fem1);
}

function cmd_rfcal(vals, iface) {
	let tag = (iface == 'wlan0') ? 'WLAN0' : ((iface == 'wlan1') ? 'WLAN1' : null);
	if (!tag) {
		warn(`factory-config: expected wlan0 or wlan1, got '${iface || ''}'\n`);
		exit(1);
	}

	let xcap = clean_uint(vals[`HW_XCAP_${tag}_AX`] || vals.HW_XCAP_AX, null);
	if (xcap != null)
		printf('xcap=%s\n', xcap);

	for (let ch in [ 'A', 'B', 'C', 'D' ]) {
		let th = clean_uint(vals[`HW_THERMAL_${ch}_${tag}`] || vals[`HW_THERMAL_${ch}`], null);
		if (th != null)
			printf('thermal%s=%s\n', ch, th);
	}

	if (iface == 'wlan1') {
		for (let ch in [ 'A', 'B', 'C', 'D' ]) {
			let v = strip_hex_commas(vals[`HW_2G_CCK_TSSI_${ch}`]);
			if (v) printf('2G_cck_tssi_%s=%s\n', ch, v);
		}
		for (let ch in [ 'A', 'B', 'C', 'D' ]) {
			let v = strip_hex_commas(vals[`HW_2G_BW40_1S_TSSI_${ch}`]);
			if (v) printf('2G_bw40_1s_tssi_%s=%s\n', ch, v);
		}
		printf('2G_rx_gain_cck=%s\n', clean_uint(vals.HW_RX_GAINGAP_2G_CCK_AB, '0'));
		printf('2G_rx_gain_ofdm=%s\n', clean_uint(vals.HW_RX_GAINGAP_2G_OFDM_AB, '0'));
	} else {
		for (let ch in [ 'A', 'B', 'C', 'D' ]) {
			let v = strip_hex_commas(vals[`HW_5G_BW40_1S_TSSI_${ch}`]);
			if (v) printf('5G_bw40_1s_tssi_%s=%s\n', ch, v);
		}
		printf('5G_rx_gain_low=%s\n', clean_uint(vals.HW_RX_GAINGAP_5GL_AB, '0'));
		printf('5G_rx_gain_mid=%s\n', clean_uint(vals.HW_RX_GAINGAP_5GM_AB, '0'));
		printf('5G_rx_gain_high=%s\n', clean_uint(vals.HW_RX_GAINGAP_5GH_AB, '0'));
	}
	printf('para_path=/etc/conf/\n');
}

function clean_gpon_sn(s) {
	if (!s || !match(s, /^[A-Za-z0-9]{12}$/))
		return '';
	return s;
}

function clean_alnum(s, def) {
	if (!s || !match(s, /^[A-Za-z0-9_-]+$/))
		return def;
	return s;
}

function cmd_gpon(vals) {
	let sn = clean_gpon_sn(vals.GPON_SN);
	let vendor = clean_alnum(vals.PON_VENDOR_ID, 'DLNK');
	let ben_rev = clean_uint(vals.PON_BEN_POL_REVERSE, '0');
	let bosa_sn = clean_alnum(vals.BOSA_SERIAL_NUMBER, '');
	let model = clean_alnum(vals.GPON_ONU_MODEL, 'DPN-FX3060V');

	printf("FACTORY_GPON_SN='%s'\n", sn);
	printf("FACTORY_PON_VENDOR='%s'\n", vendor);
	printf("FACTORY_PON_BEN_POL_REV='%s'\n", ben_rev);
	printf("FACTORY_BOSA_SN='%s'\n", bosa_sn);
	printf("FACTORY_GPON_MODEL='%s'\n", model);
}

let cmd = ARGV[0];
if (cmd == 'macs') {
	let path = ARGV[1] || DEFAULT_XML;
	cmd_macs(parse_values(decode_xml(path)));
} else if (cmd == 'rfcal') {
	let iface = ARGV[1];
	let path = ARGV[2] || DEFAULT_XML;
	cmd_rfcal(parse_values(decode_xml(path)), iface);
} else if (cmd == 'gpon') {
	let path = ARGV[1] || DEFAULT_XML;
	cmd_gpon(parse_values(decode_xml(path)));
} else {
	warn('usage: factory-config.uc macs [xml] | rfcal <wlan0|wlan1> [xml] | gpon [xml]\n');
	exit(1);
}
