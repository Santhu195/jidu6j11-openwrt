#!/usr/bin/env python3
"""Fail closed if JioRouter ipq-wifi packages omit the correct per-SKU BDF data."""
from __future__ import annotations
import os
import re
import sys
import subprocess
import tempfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
OPENWRT = ROOT / "openwrt"
SKUS = os.environ.get("SKUS", "6111 6411 6611 6711 6811 6911").split()
EXPECTED_SKUS = {"6111", "6411", "6611", "6711", "6811", "6911"}
SUFFIXES = {"ipq9574": ("ahb", "IPQ9574"), "qcn9074": ("pci", "QCN9074")}

def fail(message: str) -> None:
    raise SystemExit("ERROR: " + message)

def variant_markers(data: bytes) -> set[str]:
    return {value.decode("ascii") for value in re.findall(rb"variant=JIDU([0-9]+)m", data)}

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

# Preserve and validate the two original multi-variant sources byte-for-byte.
for suffix, (bus, _) in SUFFIXES.items():
    name = f"board-jiorouter_ax6000-jidu6j11.{suffix}"
    source = ROOT / "bdf" / name
    if not source.is_file() or source.stat().st_size == 0:
        fail(f"original custom BDF source missing or empty: {source}")
    data = source.read_bytes()
    if f"bus={bus}".encode() not in data:
        fail(f"{name} does not contain the expected ath11k bus descriptor {bus}")
    if variant_markers(data) != EXPECTED_SKUS:
        fail(f"{name} must retain all six JIDU calibration variants")
    staged_original = source_dir / name
    if not staged_original.is_file() or staged_original.read_bytes() != data:
        fail(f"original multi-variant source was not copied byte-for-byte: {name}")

# Each package selector must receive its own single-variant board container.
split_data: dict[tuple[str, str], bytes] = {}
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

    for suffix, (bus, _) in SUFFIXES.items():
        name = f"board-{board}.{suffix}"
        source = ROOT / "bdf" / name
        if not source.is_file() or source.stat().st_size == 0:
            fail(f"{package} source is missing or empty: {name}")
        data = source.read_bytes()
        if f"bus={bus}".encode() not in data:
            fail(f"{name} has the wrong ath11k bus descriptor; expected {bus}")
        markers = variant_markers(data)
        if markers != {sku}:
            fail(f"{name} must contain only JIDU{sku} calibration data; found {sorted(markers)}")
        staged = source_dir / name
        if not staged.is_file() or staged.read_bytes() != data:
            fail(f"{package} staging differs from its reviewed per-SKU source: {name}")
        split_data[(sku, suffix)] = data

print("PASS: both original 786 KB multi-variant BDF sources are preserved byte-for-byte.")
print("PASS: all twelve per-SKU BDF files contain only their matching calibration variant and correct bus.")
print("PASS: all six device DTS selectors and package configurations match their SKU BDF files.")

if "--built" not in sys.argv:
    raise SystemExit(0)
bin_dir = OPENWRT / "bin"
if not bin_dir.is_dir():
    fail("OpenWrt bin directory is missing; ipq-wifi package compilation did not run")

apk_tool = OPENWRT / "staging_dir/host/bin/apk"
if not apk_tool.is_file() or not os.access(apk_tool, os.X_OK):
    fail(f"OpenWrt host apk tool is missing or not executable: {apk_tool}")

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
        expected = split_data[(sku, suffix)]
        if not staged_file.is_file() or staged_file.stat().st_size == 0:
            fail(f"{package} package staging is missing {relative}")
        if staged_file.read_bytes() != expected:
            fail(f"{package} package staging contains unexpected data at {relative}")
        expected_members.append(relative.as_posix())
    apk_files = [p for p in bin_dir.rglob("*.apk") if p.is_file() and p.name.startswith(package + "-")]
    if not apk_files:
        fail(f"no built .apk archive found for {package}")
    for archive in apk_files:
        # OpenWrt 25.12+ emits APKv3/ADB containers, not tarballs. Use the
        # exact host apk-tools binary that produced the package to inspect it.
        with tempfile.TemporaryDirectory(prefix=f"verify-{package}-") as temp_dir:
            result = subprocess.run(
                [str(apk_tool), "--allow-untrusted", "extract", "--no-chown",
                 "--destination", temp_dir, str(archive)],
                text=True, capture_output=True
            )
            if result.returncode:
                detail = (result.stderr or result.stdout).strip()
                fail(f"OpenWrt apk extract could not inspect {archive.name}: {detail}")
            extracted = Path(temp_dir)
            for expected in expected_members:
                extracted_file = extracted / expected
                if not extracted_file.is_file() or extracted_file.stat().st_size == 0:
                    fail(f"{archive.name} does not contain {expected}")
                if extracted_file.read_bytes() != split_data[(sku, "ipq9574" if "/IPQ9574/" in expected else "qcn9074")]:
                    fail(f"{archive.name} contains unexpected board data at {expected}")

            list_file = extracted / "lib/apk/packages" / f"{package}.list"
            if not list_file.is_file():
                fail(f"{archive.name} is missing its generated APK file-list metadata")
            listed = {
                PurePosixPath(line.strip().lstrip("/")).as_posix()
                for line in list_file.read_text(errors="replace").splitlines()
                if line.strip()
            }
            for expected in expected_members:
                if expected not in listed:
                    fail(f"{archive.name} file-list metadata omits {expected}")
    print(f"PASS: {package} APK contains its exact per-SKU IPQ9574 and QCN9074 board-2.bin files and .list entries.")
print("PASS: all six built JioRouter ipq-wifi APKs contain the correct per-SKU board files.")
