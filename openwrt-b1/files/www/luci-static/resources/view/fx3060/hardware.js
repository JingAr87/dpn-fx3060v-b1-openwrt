'use strict';
'require view';
'require form';
'require rpc';
'require ui';
'require poll';
'require uci';
'require dom';

const callStatus = rpc.declare({
	object: 'luci.fx3060',
	method: 'status',
	expect: {}
});

const callHistory = rpc.declare({
	object: 'luci.fx3060',
	method: 'history',
	expect: { points: [] }
});

const callFlushFlows = rpc.declare({
	object: 'luci.fx3060',
	method: 'flush_flows',
	expect: {}
});

const callApply = rpc.declare({
	object: 'luci.fx3060',
	method: 'apply',
	expect: {}
});

const callBootStock = rpc.declare({
	object: 'luci.fx3060',
	method: 'boot_stock',
	expect: {}
});

const callSetCpuFreq = rpc.declare({
	object: 'luci.fx3060',
	method: 'set_cpu_freq',
	params: [ 'freq_khz' ],
	expect: {}
});

const callPeripherals = rpc.declare({
	object: 'luci.fx3060',
	method: 'peripherals',
	expect: {}
});

function fmtTemp(val) {
	if (val == null)
		return null;
	return Number.isInteger(val) ? String(val) : Number(val).toFixed(1);
}

function tempBadge(val) {
	if (val == null)
		return E('span', { 'class': 'label' }, _('N/A'));
	let color = '#2e7d32';
	if (val >= 80)
		color = '#c62828';
	else if (val >= 70)
		color = '#ef6c00';
	return E('span', {
		'style': 'display:inline-block;padding:2px 8px;border-radius:4px;font-weight:600;color:#fff;background:' + color
	}, fmtTemp(val) + ' °C');
}

function fmtUptime(sec) {
	sec = Math.max(0, Math.floor(sec || 0));
	const h = Math.floor(sec / 3600);
	const m = Math.floor((sec % 3600) / 60);
	if (h > 0)
		return h + 'h ' + m + 'm';
	return m + 'm';
}

function renderStatusTable(st) {
	const temps = st.temps || {};
	const fc = st.fc || {};
	const hw = fc.hw_flows || {};
	const sw = fc.sw_flows || {};
	const wan = st.wan_phy || {};
	const boot = st.boot || {};

	const wanText = wan.carrier
		? (wan.speed_mbps ? (wan.speed_mbps >= 1000 ? (wan.speed_mbps / 1000) + ' GbE (' + wan.speed_mbps + ' Mb/s)' : wan.speed_mbps + ' Mb/s') : _('Up'))
		: _('No link');

	const flowText = (hw.total != null)
		? _('%d HW flows (TCP: %d, UDP: %d, Overflow: %d) / %d SW flows').format(
			hw.total || 0, hw.tcp || 0, hw.udp || 0, hw.overflow || 0, sw.total || 0)
		: _('Unavailable');

	const bank0Badge = boot.stock_on_bank0
		? E('span', { 'style': 'margin-left:8px;padding:1px 6px;border-radius:3px;background:#1565c0;color:#fff;font-size:85%' }, _('Stock Preserved'))
		: '';

	const ser = st.ser || {};
	const serText = (ser.count > 0)
		? _('%d auto-recovery (%s)').format(ser.count, ser.last_radio || 'wifi')
		: _('0 (no resets since boot)');

	const cpu = st.cpu || {};
	let cpuVal = _('N/A');
	if (cpu.cur_khz != null) {
		const mhz = Math.round(cpu.cur_khz / 1000);
		const isOc = (cpu.cur_khz > 1200000);
		const badge = isOc
			? E('span', { 'style': 'margin-left:8px;padding:1px 6px;border-radius:3px;background:#ef6c00;color:#fff;font-size:85%;font-weight:600' }, _('OC — Runtime Only'))
			: '';
		cpuVal = E('span', {}, [
			_('%d MHz (%s)').format(mhz, cpu.governor || 'userspace'),
			badge
		]);
	}

	const rows = [
		[ _('CPU Frequency (4x Cortex-A55)'), cpuVal ],
		[ _('SoC CPU Temperature'), tempBadge(temps.soc_c) ],
		[ _('5 GHz Wi-Fi (wlan0) Temperature'), tempBadge(temps.wifi5g_c) ],
		[ _('2.4 GHz Wi-Fi (wlan1) Temperature'), tempBadge(temps.wifi2g_c) ],
		[ _('2.5GbE PHY (RTL8221B) Temperature'), tempBadge(temps.phy2g5_c) ],
		[ _('2.5GbE WAN PHY (lan1)'), wanText ],
		[ _('FleetConntrack Flows'), flowText ],
		[ _('FleetConntrack WAN Mask'), fc.wan_port_mask || _('N/A') ],
		[ _('Wi-Fi SER L2 Self-Heal'), serText ],
		[ _('Running Flash Bank'), boot.running_bank != null ? _('Bank %d (active=%s, commit=%s, try=%s)').format(
			boot.running_bank, boot.sw_active || '?', boot.sw_commit || '?', boot.sw_tryactive || '?') : _('Unknown') ],
		[ _('Bank 0 Firmware'), E('span', {}, [ boot.sw_version0 || _('Unknown'), bank0Badge ]) ],
		[ _('Bank 1 Firmware'), boot.sw_version1 || _('Unknown') ]
	];

	return E('div', { 'class': 'table' }, rows.map(function(row) {
		return E('div', { 'class': 'tr' }, [
			E('div', { 'class': 'td left', 'style': 'width:33%;font-weight:600' }, row[0]),
			E('div', { 'class': 'td left' }, row[1])
		]);
	}));
}

function renderTempChart(points) {
	if (!points || !points.length) {
		return E('div', { 'style': 'padding:14px;color:#666;border:1px solid #ddd;border-radius:4px' },
			_('Collecting temperature samples (1 sample/min since startup)...'));
	}

	const W = 640, H = 200;
	const padL = 42, padR = 14, padT = 14, padB = 26;
	const plotW = W - padL - padR;
	const plotH = H - padT - padB;

	const series = [
		{ key: 'soc',    label: _('SoC CPU'), color: '#e53935' },
		{ key: 'w5',     label: _('5 GHz Wi-Fi'), color: '#1e88e5' },
		{ key: 'w2',     label: _('2.4 GHz Wi-Fi'), color: '#43a047' },
		{ key: 'phy2g5', label: _('2.5GbE PHY'), color: '#8e24aa' }
	];

	let minT = Infinity, maxT = -Infinity;
	for (let i = 0; i < points.length; i++) {
		for (let j = 0; j < series.length; j++) {
			const v = points[i][series[j].key];
			if (v != null && !isNaN(v)) {
				if (v < minT) minT = v;
				if (v > maxT) maxT = v;
			}
		}
	}
	if (!isFinite(minT)) {
		minT = 30;
		maxT = 80;
	}
	minT = Math.floor((minT - 5) / 5) * 5;
	maxT = Math.ceil((maxT + 5) / 5) * 5;
	if (maxT - minT < 20)
		maxT = minT + 20;

	const n = points.length;
	function xPos(idx) {
		return n <= 1 ? (padL + plotW / 2) : (padL + (idx / (n - 1)) * plotW);
	}
	function yPos(val) {
		return padT + ((maxT - val) / (maxT - minT)) * plotH;
	}

	const svgParts = [];
	// Background
	svgParts.push('<rect x="' + padL + '" y="' + padT + '" width="' + plotW + '" height="' + plotH + '" fill="#fafafa" stroke="#ddd"/>');

	// Horizontal gridlines (4 intervals)
	const steps = 4;
	for (let s = 0; s <= steps; s++) {
		const tVal = minT + ((maxT - minT) * s / steps);
		const y = yPos(tVal).toFixed(1);
		svgParts.push('<line x1="' + padL + '" y1="' + y + '" x2="' + (W - padR) + '" y2="' + y + '" stroke="#e0e0e0" stroke-dasharray="3,3"/>');
		svgParts.push('<text x="' + (padL - 6) + '" y="' + (parseFloat(y) + 4) + '" text-anchor="end" font-size="11" fill="#666">' + Math.round(tVal) + '°</text>');
	}

	// X-axis uptime labels
	const firstUp = points[0].up || 0;
	const lastUp = points[n - 1].up || 0;
	const midUp = points[Math.floor((n - 1) / 2)].up || 0;
	svgParts.push('<text x="' + padL + '" y="' + (H - 6) + '" text-anchor="start" font-size="11" fill="#666">up ' + fmtUptime(firstUp) + '</text>');
	if (n > 2)
		svgParts.push('<text x="' + (padL + plotW / 2) + '" y="' + (H - 6) + '" text-anchor="middle" font-size="11" fill="#666">up ' + fmtUptime(midUp) + '</text>');
	svgParts.push('<text x="' + (W - padR) + '" y="' + (H - 6) + '" text-anchor="end" font-size="11" fill="#666">up ' + fmtUptime(lastUp) + ' (' + n + ' pts)</text>');

	// Series curves + legend stats
	const legendItems = [];
	for (let j = 0; j < series.length; j++) {
		const ser = series[j];
		const coords = [];
		let sMin = Infinity, sMax = -Infinity, sLast = null;
		for (let i = 0; i < n; i++) {
			const v = points[i][ser.key];
			if (v != null && !isNaN(v)) {
				coords.push(xPos(i).toFixed(1) + ',' + yPos(v).toFixed(1));
				if (v < sMin) sMin = v;
				if (v > sMax) sMax = v;
				sLast = v;
			}
		}
		if (coords.length === 1) {
			const xy = coords[0].split(',');
			svgParts.push('<circle cx="' + xy[0] + '" cy="' + xy[1] + '" r="3.5" fill="' + ser.color + '"/>');
		} else if (coords.length > 1) {
			svgParts.push('<polyline fill="none" stroke="' + ser.color + '" stroke-width="2" points="' + coords.join(' ') + '"/>');
		}
		const statText = (sLast != null)
			? (fmtTemp(sLast) + '°C (min ' + fmtTemp(sMin) + '° / max ' + fmtTemp(sMax) + '°)')
			: _('N/A');
		legendItems.push(E('span', { 'style': 'margin-right:16px;font-size:12px;display:inline-flex;align-items:center;gap:5px' }, [
			E('span', { 'style': 'display:inline-block;width:12px;height:3px;background:' + ser.color }),
			E('strong', {}, ser.label + ': '),
			statText
		]));
	}

	const svgWrap = E('div', { 'style': 'width:100%;max-width:780px' });
	svgWrap.innerHTML = '<svg viewBox="0 0 ' + W + ' ' + H + '" style="width:100%;height:auto;display:block">' + svgParts.join('') + '</svg>';

	return E('div', {}, [
		E('div', { 'style': 'margin-bottom:6px;display:flex;flex-wrap:wrap;gap:4px' }, legendItems),
		svgWrap
	]);
}

function addWifiOptions(section) {
	let o;

	o = section.option(form.Flag, 'ofdma_enable', _('OFDMA (Wi-Fi 6)'),
		_('Enable DL/UL OFDMA multi-user subcarrier scheduling (ofdma_enable).'));
	o.default = '1';
	o.rmempty = false;

	o = section.option(form.Flag, 'txbf', _('Transmit Beamforming (TxBF)'),
		_('Enable explicit/implicit Wi-Fi 6 transmit beamforming (txbf).'));
	o.default = '1';
	o.rmempty = false;

	o = section.option(form.Flag, 'txbf_auto_snd', _('Beamforming Auto Sounding'),
		_('Automatically trigger channel sounding frames for beamformee clients (txbf_auto_snd).'));
	o.default = '1';
	o.rmempty = false;

	o = section.option(form.Flag, 'txbf_mu', _('MU-MIMO Beamforming'),
		_('Enable downlink Multi-User MIMO beamforming for simultaneous 1x1 clients (txbf_mu, default off).'));
	o.default = '0';
	o.rmempty = false;

	o = section.option(form.Flag, 'twt_enable', _('Target Wake Time (TWT)'),
		_('Enable Wi-Fi 6 Target Wake Time power-saving negotiation for supported clients (twt_enable).'));
	o.default = '0';
	o.rmempty = false;

	o = section.option(form.Flag, 'ldpc', _('LDPC Coding'),
		_('Enable Low-Density Parity-Check forward error correction (ldpc).'));
	o.default = '1';
	o.rmempty = false;

	o = section.option(form.ListValue, 'stbc', _('STBC (Space-Time Block Coding)'),
		_('Space-Time Block Coding direction (stbc).'));
	o.value('0', _('Disabled (0)'));
	o.value('1', _('TX Only (1)'));
	o.value('2', _('RX Only (2)'));
	o.value('3', _('TX + RX (3, default)'));
	o.default = '3';

	o = section.option(form.Flag, 'ampdu', _('A-MPDU Aggregation'),
		_('Enable MAC Protocol Data Unit frame aggregation (ampdu).'));
	o.default = '1';
	o.rmempty = false;

	o = section.option(form.Flag, 'amsdu', _('A-MSDU Aggregation'),
		_('Enable MAC Service Data Unit aggregation inside A-MPDU frames (amsdu).'));
	o.default = '0';
	o.rmempty = false;

	o = section.option(form.ListValue, 'powerpercent', _('TX Power Scale'),
		_('Relative transmit power percentage applied to factory RF calibration (powerpercent).'));
	o.value('100', '100% (Default)');
	o.value('75', '75%');
	o.value('50', '50%');
	o.value('25', '25%');
	o.value('10', '10%');
	o.default = '100';

	o = section.option(form.ListValue, 'tx_mode', _('Driver TX Path Mode'),
		_('Realtek rtk_wifi6 transmit scheduling path (tx_mode=2 is stock fast path).'));
	o.value('0', _('Normal (0)'));
	o.value('1', _('Tasklet (1)'));
	o.value('2', _('Direct / Fast (2, default)'));
	o.default = '2';

	o = section.option(form.Flag, 'antdiv', _('Antenna Diversity (Developer / Experimental)'),
		_('WARNING: DPN-FX3060V B1 uses fixed 2x2 FEMs with no diversity switch. Enabling antdiv may cause severe Wi-Fi instability or hangs under load (keep OFF unless debugging).'));
	o.default = '0';
	o.rmempty = false;
}

return view.extend({
	load: function() {
		return Promise.all([
			callStatus(),
			callHistory(),
			uci.load('fx3060')
		]).then(function(res) {
			// Ensure wifi sections exist in memory on upgraded configs
			if (!uci.get('fx3060', 'wlan0'))
				uci.add('fx3060', 'wifi', 'wlan0');
			if (!uci.get('fx3060', 'wlan1'))
				uci.add('fx3060', 'wifi', 'wlan1');
			return res;
		});
	},

	handleFlushFlows: function() {
		return callFlushFlows().then(function(res) {
			if (res && res.ok)
				ui.addNotification(null, E('p', _('FleetConntrack hardware flow table flushed.')), 'info');
			else
				ui.addNotification(null, E('p', _('Failed to flush hardware flows.')), 'error');
		});
	},

	handleBootStock: function(st) {
		const ver0 = (st && st.boot && st.boot.sw_version0) || 'Stock';
		ui.showModal(_('Reboot to Stock Firmware (Bank 0)?'), [
			E('p', _('This will switch the active boot bank to Bank 0 (%s) and reboot the router. Your OpenWrt installation on Bank 1 will remain intact.').format(ver0)),
			E('div', { 'class': 'right' }, [
				E('button', {
					'class': 'btn',
					'click': ui.hideModal
				}, _('Cancel')),
				' ',
				E('button', {
					'class': 'btn cbi-button-negative important',
					'click': function() {
						ui.hideModal();
						callBootStock().then(function(res) {
							if (res && res.ok) {
								ui.addNotification(null, E('p', _('Switching to Bank 0 (%s) and rebooting...').format(res.version || ver0)), 'info');
							} else {
								ui.addNotification(null, E('p', (res && res.error) || _('Failed to switch boot bank.')), 'error');
							}
						});
					}
				}, _('Reboot to Bank 0'))
			])
		]);
	},

	render: function(data) {
		const initialStatus = data[0] || {};
		const initialHist = (data[1] && data[1].points) || [];
		const self = this;

		const statusContainer = E('div', { 'id': 'fx3060-live-status' }, renderStatusTable(initialStatus));
		const chartContainer = E('div', { 'id': 'fx3060-temp-chart' }, renderTempChart(initialHist));

		poll.add(function() {
			return callStatus().then(function(st) {
				if (st)
					dom.content(statusContainer, renderStatusTable(st));
			});
		}, 5);

		poll.add(function() {
			return callHistory().then(function(h) {
				if (h && h.points)
					dom.content(chartContainer, renderTempChart(h.points));
			});
		}, 30);

		const actionsBar = E('div', { 'style': 'margin:10px 0 18px 0;display:flex;gap:8px;flex-wrap:wrap' }, [
			E('button', {
				'class': 'btn cbi-button-action',
				'click': ui.createHandlerFn(this, 'handleFlushFlows')
			}, _('Flush Hardware Flows')),
			initialStatus.boot && initialStatus.boot.stock_on_bank0
				? E('button', {
					'class': 'btn cbi-button-negative',
					'click': function() { self.handleBootStock(initialStatus); }
				}, _('Reboot to Stock (Bank 0)'))
				: ''
		]);

		// Build three separate UCI forms for clean per-tab layout
		const mHw = new form.Map('fx3060');
		const sHw = mHw.section(form.NamedSection, 'hw', 'hw', _('SoC & FleetConntrack Offload'));
		sHw.anonymous = false;
		sHw.addremove = false;

		let o;
		o = sHw.option(form.Flag, 'hwnat', _('Hardware NAT Offload (FleetConntrack)'),
			_('Enable hardware-offloaded line-rate 2.5G + Wi-Fi 6 forwarding (/proc/fc/ctrl/hwnat).'));
		o.default = '1';
		o.rmempty = false;

		o = sHw.option(form.Flag, 'rps', _('4-Core RPS & IRQ Affinity Split'),
			_('Distribute Ethernet, PCIe Wi-Fi (5G/2.4G), and FC->Wi-Fi TX ring interrupts across all 4 Cortex-A55 cores.'));
		o.default = '1';
		o.rmempty = false;

		o = sHw.option(form.Flag, 'wifi_rx_smp', _('5 GHz Wi-Fi RX SMP Offload'),
			_('Dispatch FleetConntrack 5 GHz (wlan0) RX handoff from CPU 2 to CPU 1 via IPI (/proc/fc/ctrl/smp_dispatch_wifi_rx). Requires Hardware NAT Offload.'));
		o.default = '1';
		o.rmempty = false;

		o = sHw.option(form.Flag, 'power_save', _('SoC Unused-Block Power Save'),
			_('Power down unused SoC blocks (PE1 offload CPU, PCIe2, 10G XFI SerDes) at boot. Takes effect on reboot.'));
		o.default = '1';
		o.rmempty = false;

		o = sHw.option(form.ListValue, 'cpu_freq', _('Boot CPU Frequency (Stock Safe)'),
			_('Applied at boot and on Save & Apply. Capped at 1200 MHz for boot safety; use the Runtime Frequency panel below for experimental overclocking.'));
		o.value('400000',  '400 MHz');
		o.value('625000',  '625 MHz');
		o.value('700000',  '700 MHz');
		o.value('800000',  '800 MHz');
		o.value('900000',  '900 MHz');
		o.value('1000000', '1000 MHz (Stock Default)');
		o.value('1100000', '1100 MHz');
		o.value('1200000', '1200 MHz (Stock Max)');
		o.default = '1000000';

		o = sHw.option(form.Value, 'wan_port_mask', _('FleetConntrack WAN Port Mask'),
			_('Use "auto" to follow Network -> Interfaces WAN device (lan1=0x10, lan2=0x02, lan3=0x04, lan4=0x08), or enter an explicit hex mask.'));
		o.default = 'auto';
		o.placeholder = 'auto';

		o = sHw.option(form.Value, 'lan_ports', _('LAN Bridge Ports'),
			_('Use "auto" to bridge all non-WAN switch ports into br-lan automatically, or enter a space-separated list (e.g. lan2 lan3 lan4).'));
		o.default = 'auto';
		o.placeholder = 'auto';

		o = sHw.option(form.Flag, 'console', _('Serial Console Boot Logs'),
			_('Print hardware bring-up progress to /dev/console (disabled logs to /tmp/log/fx3060-hw.log).'));
		o.default = '1';
		o.rmempty = false;

		const mW0 = new form.Map('fx3060');
		const sW0 = mW0.section(form.NamedSection, 'wlan0', 'wifi', _('5 GHz Radio Driver Tuning (wlan0 / RTL8852CE)'));
		sW0.anonymous = false;
		sW0.addremove = false;
		addWifiOptions(sW0);

		const mW1 = new form.Map('fx3060');
		const sW1 = mW1.section(form.NamedSection, 'wlan1', 'wifi', _('2.4 GHz Radio Driver Tuning (wlan1 / RTL8192XBE)'));
		sW1.anonymous = false;
		sW1.addremove = false;
		addWifiOptions(sW1);

		const mGpon = new form.Map('fx3060');
		const sGpon = mGpon.section(form.NamedSection, 'gpon', 'gpon', _('GPON Optical WAN (Opt-In — Semtech GN25L95 + OMCI)'));
		sGpon.anonymous = false;
		sGpon.addremove = false;

		o = sGpon.option(form.Flag, 'enabled', _('Enable GPON Stack'),
			_('Disabled by default (0% CPU / 0 MB RAM). Enabling loads BOSA calibration, activates the GPON MAC on nas0, and starts omci_app + pondetect.'));
		o.default = '0';
		o.rmempty = false;

		o = sGpon.option(form.Value, 'gpon_sn', _('GPON Serial Number'),
			_('Use "auto" for factory serial number from /config/config_hs.xml, or enter a 12-character SN (e.g. DLNK12345678).'));
		o.default = 'auto';
		o.placeholder = 'auto';

		o = sGpon.option(form.Value, 'ploam_pwd', _('PLOAM Password / Registration ID'),
			_('Optional GPON PLOAM password (up to 10 ASCII characters). Leave blank if not required by your OLT.'));
		o.password = true;
		o.rmempty = true;

		o = sGpon.option(form.Value, 'loid', _('LOID (Optional)'),
			_('Optional Logical ONU ID for OMCI LOID authentication.'));
		o.rmempty = true;

		o = sGpon.option(form.Value, 'loid_pwd', _('LOID Password (Optional)'));
		o.password = true;
		o.rmempty = true;

		o = sGpon.option(form.ListValue, 'omci_mode', _('OMCI Device Mode'),
			_('Router (VEIP) terminates WAN on nas0 in OpenWrt; Bridge passes OLT VLANs through L2.'));
		o.value('router', _('Router (VEIP -> nas0)'));
		o.value('bridge', _('Bridge'));
		o.default = 'router';

		o = sGpon.option(form.Value, 'veip_slot', _('OMCI VEIP Slot ID'),
			_('Stock B1 default is 14.'));
		o.datatype = 'uinteger';
		o.default = '14';

		o = sGpon.option(form.Flag, 'led_control', _('Automatic PON / LOS LED Control'),
			_('When GPON is enabled: LOS blinks while down, PON blinks while ranging, PON solid on O5. Disable to assign LED_PON / LED_LOS manually in System -> LED Configuration.'));
		o.default = '1';
		o.rmempty = false;

		this.maps = [ mHw, mW0, mW1, mGpon ];

		return Promise.all([ mHw.render(), mW0.render(), mW1.render(), mGpon.render() ]).then(function(rendered) {
			const overviewPane = E('div', {}, [
				E('div', { 'class': 'cbi-section' }, [
					E('h3', {}, _('Live Hardware Status')),
					statusContainer,
					actionsBar
				]),
				E('div', { 'class': 'cbi-section' }, [
					E('h3', {}, _('Temperature History Since Startup')),
					chartContainer
				])
			]);

			const cpuInfo = initialStatus.cpu || {};
			const availFreqs = (cpuInfo.avail_khz && cpuInfo.avail_khz.length)
				? cpuInfo.avail_khz
				: [ 400000, 625000, 700000, 800000, 900000, 1000000, 1100000, 1200000 ];
			const curFreq = cpuInfo.cur_khz || 1000000;
			const freqSelect = E('select', { 'class': 'cbi-input-select', 'style': 'min-width:240px' },
				availFreqs.map(function(khz) {
					const mhz = Math.round(khz / 1000);
					let label = mhz + ' MHz';
					if (khz === 1000000) label += ' (Stock Default)';
					else if (khz === 1200000) label += ' (Stock Max)';
					else if (khz > 1200000) label += ' (OC — Experimental, 1.0V)';
					const opt = E('option', { 'value': String(khz) }, label);
					if (khz === curFreq) opt.selected = true;
					return opt;
				})
			);
			const freqResult = E('span', { 'style': 'margin-left:10px;font-size:90%' }, '');
			const freqApplyBtn = E('button', {
				'class': 'btn cbi-button-action',
				'click': function(ev) {
					ev.preventDefault();
					const target = parseInt(freqSelect.value, 10);
					freqApplyBtn.disabled = true;
					freqResult.textContent = _('Applying %d MHz...').format(Math.round(target / 1000));
					callSetCpuFreq(target).then(function(res) {
						freqApplyBtn.disabled = false;
						if (res && res.ok) {
							freqResult.textContent = _('Active: %d MHz (runtime only)').format(Math.round((res.cur_khz || target) / 1000));
							ui.addNotification(null, E('p', _('CPU frequency set to %d MHz (runtime only; will revert to Boot CPU Frequency on reboot).').format(Math.round((res.cur_khz || target) / 1000))), 'info');
							callStatus().then(function(st) {
								if (st) dom.content(statusContainer, renderStatusTable(st));
							});
						} else {
							freqResult.textContent = (res && res.error) || _('Failed');
							ui.addNotification(null, E('p', (res && res.error) || _('Failed to set CPU frequency.')), 'error');
						}
					}).catch(function(err) {
						freqApplyBtn.disabled = false;
						freqResult.textContent = String(err);
					});
				}
			}, _('Apply Now (Runtime Only)'));

			const runtimeOcPane = E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Runtime CPU Frequency & Experimental Overclock')),
				E('div', { 'class': 'cbi-section-descr' },
					_('Change live CPU frequency immediately without saving to boot config. Overclock steps (>1200 MHz at fixed 1.0V) are strictly runtime-only so any lockup auto-recovers via the 30-second hardware watchdog.')),
				E('div', { 'style': 'display:flex;align-items:center;gap:8px;flex-wrap:wrap;padding:6px 0' }, [
					freqSelect,
					freqApplyBtn,
					freqResult
				])
			]);

			const hwPane = E('div', {}, [ rendered[0], runtimeOcPane ]);

			function statusPill(text, bg) {
				return E('span', {
					'style': 'display:inline-block;padding:2px 8px;border-radius:4px;font-weight:600;color:#fff;font-size:85%;background:' + bg
				}, text);
			}

			function renderPeripheralsTables(data) {
				const pon = (data && data.pon) || {};
				const gpon = (data && data.gpon) || {};
				const fxs = (data && data.fxs) || {};

				const gponRows = [];
				if (gpon.active) {
					const st = gpon.onu_state || 'O1';
					const stColor = (st === 'O5') ? '#2e7d32' : ((st === 'O2' || st === 'O3' || st === 'O4') ? '#ef6c00' : '#757575');
					const daemons = [
						'omci_app: ' + (gpon.omci_running ? 'UP' : 'DOWN'),
						'pondetect: ' + (gpon.pondetect_running ? 'UP' : 'DOWN')
					].join(' | ');
					const nas = gpon.nas0 || {};
					const pm = gpon.pm || {};
					gponRows.push(
						[ _('GPON Stack'), statusPill(_('Active'), '#2e7d32') ],
						[ _('PLOAM State'), statusPill(gpon.onu_state_label || st, stColor) ],
						[ _('ONU ID / EqD'), (gpon.onu_id != null ? String(gpon.onu_id) : _('Unassigned')) + (gpon.eqd != null ? ' (EqD: ' + gpon.eqd + ')' : '') ],
						[ _('Active GPON SN'), gpon.active_sn || gpon.factory_sn || gpon.configured_sn || _('N/A') ],
						[ _('PON Mode / Rate'), gpon.mode_speed || _('GPON 2.5G/1.25G') ],
						[ _('Daemons'), daemons ],
						[ _('OLT Vendor / Equip ID'), (gpon.olt_vendor || gpon.olt_eqid) ? ((gpon.olt_vendor || '?') + ' / ' + (gpon.olt_eqid || '?')) : _('Waiting for OMCI ME 131') ],
						[ _('OMCC / T-CONTs'), 'OMCC: ' + (gpon.omcc_port != null ? gpon.omcc_port : '-') + ' | T-CONTs: ' + ((gpon.tconts && gpon.tconts.length) ? gpon.tconts.join(', ') : _('None')) ],
						[ _('GEM Flows (US / DS)'), 'US: ' + ((gpon.us_flows && gpon.us_flows.length) ? gpon.us_flows.join(', ') : _('None')) + ' | DS: ' + ((gpon.ds_flows && gpon.ds_flows.length) ? gpon.ds_flows.join(', ') : _('None')) ],
						[ _('WAN Netdev (nas0)'), E('span', {}, [
							statusPill(nas.carrier ? _('Carrier UP') : _('No Carrier'), nas.carrier ? '#2e7d32' : '#757575'),
							' RX: ' + (nas.rx_packets || 0) + ' pkts (' + (nas.rx_bytes || 0) + ' B) | TX: ' + (nas.tx_packets || 0) + ' pkts (' + (nas.tx_bytes || 0) + ' B)'
						]) ],
						[ _('FEC / BIP-8 Counters'), 'BIP: ' + (pm.bip_errors != null ? pm.bip_errors : '-') + ' | FEC Corr: ' + (pm.fec_corrected != null ? pm.fec_corrected : '-') + ' | FEC Uncorr: ' + (pm.fec_uncorrected != null ? pm.fec_uncorrected : '-') ]
					);
				} else {
					gponRows.push(
						[ _('GPON Stack'), statusPill(_('Disabled — 0 MB RAM / 0% CPU overhead'), '#1565c0') ],
						[ _('Factory GPON SN'), gpon.factory_sn || _('Not found in /config/config_hs.xml') ],
						[ _('Configured Mode'), (gpon.omci_mode || 'router') + (gpon.led_control ? ' (Auto PON/LOS LEDs when enabled)' : ' (Manual LEDs)') ]
					);
				}

				const ponRows = [];
				if (pon.present) {
					const rxBadge = pon.rx_los
						? statusPill(_('LOS (No Optical Signal)'), '#757575')
						: statusPill(Number(pon.rx_power_dbm).toFixed(2) + ' dBm', '#2e7d32');
					const txBadge = pon.tx_disable
						? statusPill(_('Laser Disabled (Safe)'), '#1565c0')
						: (pon.tx_fault
							? statusPill(_('TX Fault'), '#c62828')
							: statusPill(pon.tx_power_dbm != null ? Number(pon.tx_power_dbm).toFixed(2) + ' dBm' : _('Active'), '#2e7d32'));
					const calBadge = pon.bosa_calibrated
						? statusPill(_('Calibrated (rtkbosa_k.bin)'), '#2e7d32')
						: statusPill(_('Uncalibrated (GPON disabled)'), '#757575');
					ponRows.push(
						[ _('Transceiver'), E('span', {}, [ (pon.bosa_model || 'SFF-8472') + ' (' + pon.i2c_bus + ' @ ' + pon.i2c_addr + ') ', calBadge ]) ],
						[ _('RX Optical Power'), rxBadge ],
						[ _('TX Laser State'), txBadge ],
						[ _('TX Bias Current'), pon.tx_bias_ma != null ? Number(pon.tx_bias_ma).toFixed(3) + ' mA' : _('N/A') ],
						[ _('Supply Voltage (Vcc)'), pon.vcc_v != null ? Number(pon.vcc_v).toFixed(3) + ' V' : _('N/A') ],
						[ _('BOSA Temperature'), pon.temp_c != null ? Number(pon.temp_c).toFixed(2) + ' °C' + (pon.bosa_calibrated ? '' : ' (' + _('raw, uncalibrated') + ')') : _('N/A') ],
						[ _('SFF-8472 Status Byte'), pon.status_hex || _('N/A') ]
					);
				} else {
					ponRows.push([ _('Transceiver Status'), statusPill(pon.error || _('Not detected'), '#757575') ]);
				}

				const fxsRows = [
					[ _('Kernel VoIP Driver'), fxs.driver_loaded ? statusPill(_('Loaded (char major ') + (fxs.char_major || '?') + ')', '#2e7d32') : statusPill(_('Not Loaded'), '#757575') ],
					[ _('SLIC Hardware'), fxs.slic_chip || _('Not probed') ],
					[ _('VoIP DSP Coprocessor'), fxs.dsp_active
						? statusPill(_('Active'), '#2e7d32')
						: statusPill(_('Standby — 0 MB RAM / 0% CPU overhead'), '#1565c0') ],
					[ _('Channels / SLICs'), _('%d channel(s), %d SLIC(s)').format(fxs.channels || 0, fxs.slic_count || 0) ],
					[ _('Supported Codecs'), (fxs.codecs && fxs.codecs.length) ? fxs.codecs.join(', ') : _('N/A') ],
					[ _('Driver Build'), fxs.version || _('N/A') ]
				];

				function mkTable(rows) {
					return E('div', { 'class': 'table' }, rows.map(function(row) {
						return E('div', { 'class': 'tr' }, [
							E('div', { 'class': 'td left', 'style': 'width:33%;font-weight:600' }, row[0]),
							E('div', { 'class': 'td left' }, row[1])
						]);
					}));
				}

				return E('div', {}, [
					E('div', { 'class': 'cbi-section' }, [
						E('h3', {}, _('GPON Registration, OMCI & Live Counters')),
						E('div', { 'class': 'cbi-section-descr' },
							_('Queried strictly on demand when this tab is open or refreshed. Zero background polling when closed or disabled.')),
						mkTable(gponRows)
					]),
					E('div', { 'class': 'cbi-section' }, [
						E('h3', {}, _('Optical Transceiver (Semtech GN25L95 — SFF-8472 A2h DOM)')),
						E('div', { 'class': 'cbi-section-descr' },
							_('Direct I2C DOM readings from /dev/i2c-0 @ 0x51. Temperature & power LUTs calibrate automatically when GPON is enabled.')),
						mkTable(ponRows)
					]),
					E('div', { 'class': 'cbi-section' }, [
						E('h3', {}, _('FXS Analog Telephone Port (Lantiq DuSLIC-XS)')),
						E('div', { 'class': 'cbi-section-descr' },
							_('Read-only hardware status for the on-board SLIC. The 2.65 MB VoIP DSP firmware stays unloaded in standby so FXS uses zero background RAM or CPU when unused.')),
						mkTable(fxsRows)
					])
				]);
			}

			const periphContent = E('div', { 'style': 'padding:10px 0;color:#666' },
				_('Click "Probe Now" to query optical transceiver DOM and FXS SLIC hardware on demand.'));
			let periphLoaded = false;

			const periphRefreshBtn = E('button', {
				'class': 'btn cbi-button cbi-button-action',
				'click': function(ev) {
					ev.preventDefault();
					periphRefreshBtn.disabled = true;
					periphRefreshBtn.textContent = _('Probing...');
					callPeripherals().then(function(data) {
						periphLoaded = true;
						periphRefreshBtn.disabled = false;
						periphRefreshBtn.textContent = _('Probe / Refresh');
						dom.content(periphContent, renderPeripheralsTables(data));
					}).catch(function(err) {
						periphRefreshBtn.disabled = false;
						periphRefreshBtn.textContent = _('Probe / Refresh');
						dom.content(periphContent, E('div', { 'class': 'alert-message warning' }, String(err)));
					});
				}
			}, _('Probe / Refresh'));

			const periphPane = E('div', {}, [
				rendered[3],
				E('div', { 'class': 'cbi-section' }, [
					E('div', { 'style': 'display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px;margin-bottom:8px' }, [
						E('div', { 'class': 'cbi-section-descr', 'style': 'margin:0' },
							_('On-demand peripheral diagnostics. Neither GPON (when disabled) nor FXS runs any background daemon.')),
						periphRefreshBtn
					]),
					periphContent
				])
			]);

			const tabs = [
				{ id: 'overview',    title: _('Overview & Thermals'), body: overviewPane },
				{ id: 'hardware',    title: _('Hardware & Offload'), body: hwPane },
				{ id: 'wifi5g',      title: _('Wi-Fi 6 (5 GHz)'), body: rendered[1] },
				{ id: 'wifi2g',      title: _('Wi-Fi 6 (2.4 GHz)'), body: rendered[2] },
				{ id: 'peripherals', title: _('Peripherals (PON & FXS)'), body: periphPane }
			];

			const tabNav = E('ul', { 'class': 'cbi-tabmenu' });
			const panesWrap = E('div', { 'class': 'cbi-section-node' });

			function activateTab(id) {
				for (let i = 0; i < tabs.length; i++) {
					const active = (tabs[i].id === id);
					tabs[i].li.className = active ? 'cbi-tab' : 'cbi-tab-disabled';
					tabs[i].body.style.display = active ? '' : 'none';
				}
				if (id === 'peripherals' && !periphLoaded)
					periphRefreshBtn.click();
			}

			for (let i = 0; i < tabs.length; i++) {
				const t = tabs[i];
				t.li = E('li', { 'class': i === 0 ? 'cbi-tab' : 'cbi-tab-disabled' }, [
					E('a', {
						'href': '#',
						'click': function(ev) {
							ev.preventDefault();
							activateTab(t.id);
						}
					}, t.title)
				]);
				if (i !== 0)
					t.body.style.display = 'none';
				tabNav.appendChild(t.li);
				panesWrap.appendChild(t.body);
			}

			return E('div', { 'class': 'cbi-map' }, [
				E('h2', {}, _('DPN-FX3060V B1 Hardware')),
				E('div', { 'class': 'cbi-map-descr' },
					_('Live telemetry, temperature history, FleetConntrack offload, and Realtek Wi-Fi 6 driver tuning.')),
				tabNav,
				panesWrap
			]);
		});
	},

	handleSave: function(ev) {
		const tasks = (this.maps || []).map(function(m) { return m.save(); });
		return Promise.all(tasks);
	},

	handleSaveApply: function(ev, mode) {
		return this.handleSave(ev).then(function() {
			return ui.changes.apply(mode == '0');
		}).then(function() {
			return callApply();
		}).then(function(res) {
			if (res && res.ok)
				ui.addNotification(null, E('p', _('Hardware & Wi-Fi 6 settings applied via hw-init reload.')), 'info');
		});
	},

	handleReset: function() {
		return Promise.all((this.maps || []).map(function(m) { return m.reset(); }));
	}
});
