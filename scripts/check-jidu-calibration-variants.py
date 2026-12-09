#!/usr/bin/env python3
"""Verify that every JIDU Device Tree calibration variant exists in both BDF files."""
from pathlib import Path
import re
import sys

ROOT = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]
OPENWRT = ROOT / "openwrt"
SKUS = ("6111", "6411", "6611", "6711", "6811", "6911")
EXPECTED = {f"JIDU{sku}m" for sku in SKUS}

BDFS = (
    ("IPQ9574", ROOT / "bdf/board-jiorouter_ax6000-jidu6j11.ipq9574", b"ahb"),
    ("QCN9074", ROOT / "bdf/board-jiorouter_ax6000-jidu6j11.qcn9074", b"pci"),
)

def fail(message: str) -> None:
    print(f"ERROR: {message}", file=sys.stderr)
    raise SystemExit(1)

for label, path, bus in BDFS:
    if not path.is_file():
        fail(f"{label} BDF file is missing: {path}")
    data = path.read_bytes()
    pattern = re.compile(
        rb"bus=" + bus +
        rb",qmi-chip-id=0,qmi-board-id=255,variant=([A-Za-z0-9]+)"
    )
    found_list = [item.decode("ascii") for item in pattern.findall(data)]
    found = set(found_list)
    if len(found_list) != len(SKUS) or found != EXPECTED:
        fail(
            f"{label} BDF variant keys do not match the six expected SKUs; "
            f"expected={sorted(EXPECTED)}, found={sorted(found)}, "
            f"records={len(found_list)}"
        )
    print(f"{label} BDF: six exact SKU calibration keys verified.")

dts_dir = OPENWRT / "target/linux/qualcommbe/dts"
for sku in SKUS:
    variant = f"JIDU{sku}m"
    dts = dts_dir / f"ipq9554-jiorouter-ax6000-jidu{sku}.dts"
    if not dts.is_file():
        fail(f"DTS for JIDU{sku} is missing: {dts}")
    source = dts.read_text(encoding="utf-8")
    for node in ("wifi0", "wifi1"):
        match = re.search(rf"&{node}\s*\{{([^}}]*)\}}", source, re.S)
        if not match:
            fail(f"{dts.name}: &{node} node is missing")
        values = re.findall(
            r'qcom,calibration-variant\s*=\s*"([^"]+)"\s*;',
            match.group(1)
        )
        if values != [variant]:
            fail(
                f"{dts.name} &{node}: expected exactly {variant!r}, "
                f"found {values!r}"
            )
    print(f"JIDU{sku}: wifi0 and wifi1 both request {variant}.")

print("PASS: all six DTS profiles match both binary BDF variant inventories.")
