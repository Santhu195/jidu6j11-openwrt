#!/usr/bin/env python3
"""Apply checksum-guarded local overrides to the pinned OpenWrt packages feed."""
from __future__ import annotations
from pathlib import Path
import shutil
import sys

def fail(message: str) -> None:
    print(f"::error::{message}", file=sys.stderr)
    raise SystemExit(1)

def replace_once(path: Path, old: str, new: str, label: str) -> None:
    content = path.read_text(encoding="utf-8")
    count = content.count(old)
    if count != 1:
        fail(f"{label}: expected exactly one source match, found {count}")
    path.write_text(content.replace(old, new, 1), encoding="utf-8")

def require_lines(path: Path, expected: tuple[str, ...], label: str) -> None:
    lines = set(path.read_text(encoding="utf-8").splitlines())
    for line in expected:
        if line not in lines:
            fail(f"{label}: pinned source check failed: {line}")

def main() -> None:
    if len(sys.argv) != 3:
        fail("usage: apply-package-overrides.py <repo-root> <packages-feed>")
    repo_root = Path(sys.argv[1]).resolve()
    feed = Path(sys.argv[2]).resolve()
    adguard_make = feed / "net/adguardhome/Makefile"
    tailscale_make = feed / "net/tailscale/Makefile"
    tailscale_init = feed / "net/tailscale/files/tailscale.init"
    for path in (adguard_make, tailscale_make, tailscale_init):
        if not path.is_file():
            fail(f"Required pinned package source is missing: {path}")

    require_lines(adguard_make, (
        "PKG_VERSION:=1.0.0",
        "PKG_HASH:=fb7b67a40bcd81063cf0f7fbc5c27cd5ae71cc6434a4b5342885ebb3e51586d6",
        "FRONTEND_HASH:=70537426c7438ccce1f0997843676042bd01a7fa09cd5cd1a464bcb9e65152c5",
    ), "AdGuard Home")
    replace_once(adguard_make, "PKG_RELEASE:=1", "PKG_RELEASE:=2", "AdGuard Home release")

    require_lines(tailscale_make, (
        "PKG_VERSION:=1.104.6",
        "PKG_HASH:=a6ea0771776ab9d3b93147cc221ad02f1b75073ce34380bb29d58b7df9863f44",
    ), "Tailscale")
    replace_once(tailscale_make, "PKG_RELEASE:=1", "PKG_RELEASE:=2", "Tailscale release")

    replace_once(
        tailscale_init,
        "  /usr/sbin/tailscaled --cleanup\n\n  procd_open_instance",
        "  service_running || /usr/sbin/tailscaled --cleanup\n\n  procd_open_instance",
        "Tailscale start cleanup",
    )
    replace_once(
        tailscale_init,
        "  procd_set_param command /usr/sbin/tailscaled\n",
        "  procd_set_param command /usr/sbin/tailscaled\n  procd_set_param file /usr/sbin/tailscaled\n",
        "Tailscale procd binary tracking",
    )
    replace_once(tailscale_init, "stop_service() {", "service_stopped() {", "Tailscale stop hook")

    patch_dir = feed / "net/adguardhome/patches"
    patch_dir.mkdir(parents=True, exist_ok=True)
    for name in (
        "100-dnsforward-release-lock-before-network-io.patch",
        "101-filtering-remove-forced-free-os-memory.patch",
    ):
        src = repo_root / "patches/packages/adguardhome" / name
        if not src.is_file():
            fail(f"AdGuard source patch is missing: {src}")
        patch = src.read_text(encoding="utf-8")
        if not patch.startswith("--- a/") or "\n+++ b/" not in patch:
            fail(f"AdGuard source patch is not a unified diff: {src}")
        shutil.copyfile(src, patch_dir / name)

    require_lines(adguard_make, ("PKG_RELEASE:=2",), "AdGuard Home release result")
    require_lines(tailscale_make, ("PKG_RELEASE:=2",), "Tailscale release result")
    init = tailscale_init.read_text(encoding="utf-8")
    for token in (
        "service_running || /usr/sbin/tailscaled --cleanup",
        "procd_set_param file /usr/sbin/tailscaled",
        "service_stopped() {",
    ):
        if token not in init:
            fail(f"Tailscale init override missing after edit: {token}")
    if "stop_service() {" in init:
        fail("Legacy Tailscale stop_service hook remains after override")

    print("AdGuard Home 1.0.0 and Tailscale 1.104.6 pins verified.")
    print("Applied lifecycle overrides and installed two AdGuard source patches.")

if __name__ == "__main__":
    main()
