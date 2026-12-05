#!/usr/bin/env python3
"""Patch LuCI 29_ports.js for DPN-FX3060V B1 port speed and bridge-zone accuracy.

Fixes three issues in OpenWrt 25.12 LuCI Status -> Port status:
1. ca-ne returns 10M/Half for unplugged switch ports; check !carrier before
   formatting speed so down ports render as 'no link' instead of '10 M (H)'.
2. lan1 (Port 4, external RTL8221B 2.5G PHY) reports 10M via ca-ne ethtool;
   read /var/run/lan1_speed (populated by hotplug on wan/lan1 up) and use it
   when carrier is up.
3. br-lan is created externally via brctl (stock 5.10.70 lacks
   CONFIG_BRIDGE_VLAN_FILTERING), so UCI has no bridge device section; fall
   back to live l3dev.getPorts() in buildInterfaceMapping() so lan2..lan4
   show the green LAN zone bar and network tooltip.
"""

from pathlib import Path
import sys

REPLACEMENTS = [
    (
        "const ports=resolveVLANPorts(l3dev.getName(),vlanmap);",
        "if(!vlanmap[l3dev.getName()]&&l3dev.isBridge()){const bp=(l3dev.getPorts()||[]).map(d=>d.getName());if(bp.length)vlanmap[l3dev.getName()]=bp;}const ports=resolveVLANPorts(l3dev.getName(),vlanmap);",
    ),
    (
        "function formatSpeed(carrier,speed,duplex){if((speed>0)&&duplex){",
        "function formatSpeed(carrier,speed,duplex){if(!carrier)return _('no link');if((speed>0)&&duplex){",
    ),
    (
        "uci.load('network')]).then((data)=>{",
        "uci.load('network'),L.resolveDefault(fs.read('/var/run/lan1_speed'),'')]).then((data)=>{",
    ),
    (
        "pseMap=data[5]||{};",
        "lan1Speed=parseInt((data[5]||'').trim(),10)||0,pseMap=data[6]||{};",
    ),
    (
        "const speed=port.netdev.getSpeed();const duplex=port.netdev.getDuplex();const carrier=port.netdev.getCarrier();",
        "let speed=port.netdev.getSpeed();const duplex=port.netdev.getDuplex();const carrier=port.netdev.getCarrier();if(port.device==='lan1'&&carrier&&lan1Speed>0&&(speed<=10||speed<lan1Speed))speed=lan1Speed;",
    ),
]


def patch_file(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if "lan1Speed" in text and "if(!carrier)return _('no link');" in text and "l3dev.isBridge()" in text:
        print(f"{path}: already patched")
        return

    for old, new in REPLACEMENTS:
        if old not in text:
            raise SystemExit(f"ERROR: expected snippet not found in {path}: {old!r}")
        text = text.replace(old, new, 1)

    path.write_text(text, encoding="utf-8")
    print(f"{path}: patched 5 LuCI port-status snippets")


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <path/to/29_ports.js>", file=sys.stderr)
        return 2
    patch_file(Path(sys.argv[1]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
