#!/usr/bin/env python3
"""Fail closed if JioRouter ipq-wifi board packages omit custom BDF data."""

from __future__ import annotations

import os
import sys
import tarfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
OPENWRT = ROOT / "openwrt"
SKUS = os.environ.get("SKUS", "6111 6411 6611 6711 6811 6911").split()
EXPECTED_SKUS = {"6111", "6411", "6611", "6711", "6811", "6911"}
SUFFIXES = {
    "ipq9574": ("ahb", "IPQ9574"),
    "qcn9074": ("pci", "QCN9074"),
}


def fail(message: str) -> None:
    raise SystemExit("ERROR: " + message)


if len(SKUS) != 6 or set(SKUS) != EXPECTED_SKUS or len(set(SKUS)) != 6:
    fail(f"SKUS must contain each supported JioRouter SKU exactly once: {sorted(EXPECTED_SKUS)}")

ipq_wifi_dir = OPENWRT / "package/firmware/ipq-wifi"
source_dir = ipq_wifi_dir / "src"
makefile = ipq_wifi_dir / "Makefile"
config = OPENWRT / ".config"
if not makefile.is_file() or not config.is_file():
    fail("OpenWrt ipq-wifi Makefile or resolved .config is missing")

makefile_text = makefile.read_text()
config_lines = set(config.read_text().splitlines())

source_data: dict[str, bytes] = {}
for suffix, (bus, _) in SUFFIXES.items():
    source = ROOT / "bdf" / f"board-jiorouter_ax6000-jidu6j11.{suffix}"
    if not source.is_file() or source.stat().st_size == 0:
        fail(f"custom source BDF missing or empty: {source}")
    data = source.read_bytes()
    if f"bus={bus}".encode() not in data:
        fail(f"{source.name} does not contain the expected ath11k bus descriptor {bus}")
    for sku in SKUS:
        marker = f"variant=JIDU{sku}m".encode()
        if marker not in data:
            fail(f"{source.name} does not contain the calibration variant JIDU{sku}")
    source_data[suffix] = data

for sku in SKUS:
    board = f"jiorouter_ax6000-jidu{sku}"
    package = f"ipq-wifi-{board}"
    if f"generate-ipq-wifi-package,{board}," not in makefile_text:
        fail(f"upstream ipq-wifi Makefile does not generate {package}")
    dts = OPENWRT / "target/linux/qualcommbe/dts" / f"ipq9554-jiorouter-ax6000-jidu{sku}.dts"
    if not dts.is_file():
        fail(f"device DTS for JIDU{sku} is missing")
    if f'qcom,calibration-variant = "JIDU{sku}";' not in dts.read_text():
        fail(f"device DTS for JIDU{sku} does not request its matching BDF variant")
    device_symbol = f"CONFIG_TARGET_DEVICE_qualcommbe_ipq95xx_DEVICE_{board}=y"
    if device_symbol not in config_lines:
        fail(f"JIDU{sku} device profile is not enabled in .config")

    for suffix in SUFFIXES:
        staged = source_dir / f"board-{board}.{suffix}"
        if not staged.is_file() or staged.stat().st_size == 0:
            fail(f"{package} has no non-empty board-{board}.{suffix} source")
        if staged.read_bytes() != source_data[suffix]:
            fail(f"per-SKU BDF {staged.name} differs from the reviewed multi-variant source")

print("PASS: all six package selectors match both non-empty custom BDF files.")
print("PASS: both custom BDF containers include all six JIDU variants and the correct AHB/PCI bus.")

if "--built" not in sys.argv:
    raise SystemExit(0)

bin_dir = OPENWRT / "bin"
if not bin_dir.is_dir():
    fail("OpenWrt bin directory is missing; ipq-wifi package compilation did not run")

for sku in SKUS:
    board = f"jiorouter_ax6000-jidu{sku}"
    package = f"ipq-wifi-{board}"
    package_dirs = []
    for idir in OPENWRT.glob("build_dir/**/ipq-wifi-*/ipkg-*"):
        candidate = idir / package
        if candidate.is_dir():
            package_dirs.append(candidate)
    if len(package_dirs) != 1:
        fail(f"expected one compiled staging directory for {package}, found {len(package_dirs)}")

    package_dir = package_dirs[0]
    expected_members = []
    for suffix, (_, chip) in SUFFIXES.items():
        relative = Path("rootfs-overlay/lib/firmware/ath11k") / chip / "hw1.0/board-2.bin"
        staged_file = package_dir / relative
        source_file = ROOT / "bdf" / f"board-jiorouter_ax6000-jidu6j11.{suffix}"
        if not staged_file.is_file() or staged_file.stat().st_size == 0:
            fail(f"{package} package staging is missing {relative}")
        if staged_file.read_bytes() != source_file.read_bytes():
            fail(f"{package} package staging contains unexpected data at {relative}")
        expected_members.append(relative.as_posix())

    apk_files = [
        path for path in bin_dir.rglob("*.apk")
        if path.is_file() and path.name.startswith(package + "-")
    ]
    if not apk_files:
        fail(f"no built .apk archive found for {package}")

    for archive in apk_files:
        try:
            with tarfile.open(archive, "r:*") as package_tar:
                members = {
                    PurePosixPath(member.name).as_posix().lstrip("./")
                    for member in package_tar.getmembers()
                    if member.isfile()
                }
                for expected in expected_members:
                    if expected not in members:
                        fail(f"{archive.name} does not contain {expected}")
                list_members = [
                    member for member in package_tar.getmembers()
                    if member.isfile()
                    and member.name.startswith("lib/apk/packages/")
                    and member.name.endswith(".list")
                ]
                if not list_members:
                    fail(f"{archive.name} is missing its APK file-list metadata")
                list_contents = []
                for member in list_members:
                    stream = package_tar.extractfile(member)
                    if stream:
                        list_contents.append(stream.read().decode("utf-8", errors="replace"))
                for expected in expected_members:
                    if not any(expected in listing for listing in list_contents):
                        fail(f"{archive.name} file-list metadata omits {expected}")
        except tarfile.TarError as exc:
            fail(f"cannot inspect package archive {archive}: {exc}")

    print(f"PASS: {package} contains both board-2.bin files and matching APK file-list entries.")

print("PASS: all six built JioRouter ipq-wifi packages contain both custom board-2.bin files.")
