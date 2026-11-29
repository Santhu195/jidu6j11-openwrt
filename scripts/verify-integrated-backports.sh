#!/usr/bin/env bash
set -Eeuo pipefail

# Run from the prepared OpenWrt source tree:
#   bash ../scripts/verify-integrated-backports.sh ..
#
# This check must remain source-only. "make package/.../prepare" uses
# OpenWrt's HOST_GZIP (libdeflate-gzip), which is built by the later host-tools
# stage. Download the pinned archives and use the runner's system tar instead.

ROOT="${1:-..}"
ROOT="$(cd "$ROOT" && pwd)"
FEED="$PWD/feeds/packages"
VERIFY_TMP="$(mktemp -d "${TMPDIR:-/tmp}/jidu-backport-source.XXXXXX")"
trap 'rm -rf "$VERIFY_TMP"' EXIT

echo "===== Tailscale 1.104.6 upgrade lifecycle ====="
TS_MK="$FEED/net/tailscale/Makefile"
TS_INIT="$FEED/net/tailscale/files/tailscale.init"
grep -Fqx 'PKG_VERSION:=1.104.6' "$TS_MK"
grep -Fqx 'PKG_RELEASE:=2' "$TS_MK"
grep -Fqx 'PKG_HASH:=a6ea0771776ab9d3b93147cc221ad02f1b75073ce34380bb29d58b7df9863f44' "$TS_MK"
grep -Fq 'service_running || /usr/sbin/tailscaled --cleanup' "$TS_INIT"
grep -Fq 'procd_set_param file /usr/sbin/tailscaled' "$TS_INIT"
grep -Fq 'service_stopped() {' "$TS_INIT"
! grep -Fq 'stop_service() {' "$TS_INIT"
grep -Fq 'TS_DEBUG_FIREWALL_MODE="$fw_mode"' "$TS_INIT"

echo "===== AdGuard Home 1.0.0 preserved version, hashes and source patches ====="
AGH_MK="$FEED/net/adguardhome/Makefile"
grep -Fqx 'PKG_VERSION:=1.0.0' "$AGH_MK"
grep -Fqx 'PKG_RELEASE:=2' "$AGH_MK"
grep -Fqx 'PKG_HASH:=fb7b67a40bcd81063cf0f7fbc5c27cd5ae71cc6434a4b5342885ebb3e51586d6' "$AGH_MK"
grep -Fqx 'FRONTEND_HASH:=70537426c7438ccce1f0997843676042bd01a7fa09cd5cd1a464bcb9e65152c5' "$AGH_MK"
test -s "$AGH_MK"

# "download" validates both the Go source and frontend hashes but does not
# require the OpenWrt host-side libdeflate-gzip executable.
make package/feeds/packages/adguardhome/download V=s
AGH_ARCHIVE="$PWD/dl/adguardhome-1.0.0.tar.gz"
test -s "$AGH_ARCHIVE"
mkdir -p "$VERIFY_TMP/adguardhome"
tar -xzf "$AGH_ARCHIVE" -C "$VERIFY_TMP/adguardhome"
AGH_DNS="$(find "$VERIFY_TMP/adguardhome" -type f -path '*/internal/dnsforward/dnsforward.go' -print -quit)"
AGH_FILTER="$(find "$VERIFY_TMP/adguardhome" -type f -path '*/internal/filtering/filtering.go' -print -quit)"
test -n "$AGH_DNS" && test -n "$AGH_FILTER"
AGH_SRC="${AGH_DNS%/internal/dnsforward/dnsforward.go}"

# Apply the exact patches copied into the pinned feed by prepare.sh, in the
# same sorted order used by OpenWrt's package patch series.
shopt -s nullglob
agh_patches=("$FEED/net/adguardhome/patches/"*.patch)
[ "${#agh_patches[@]}" -eq 2 ] || {
  echo "::error::Expected the two pinned AdGuard Home source patches, found ${#agh_patches[@]}"
  exit 1
}
for patch_file in "${agh_patches[@]}"; do
  patch --batch --forward -p1 -d "$AGH_SRC" < "$patch_file"
done
bash "$ROOT/scripts/verify-adguardhome-backports.sh" \
  "$AGH_SRC/internal/dnsforward/dnsforward.go" \
  "$AGH_SRC/internal/filtering/filtering.go"

echo "===== mbedTLS 3.6.8 ARMv8 acceleration ====="
# As above, fetch and unpack the checked archive without invoking Build/Prepare.
make package/libs/mbedtls/download V=s
MBED_ARCHIVE="$PWD/dl/mbedtls-3.6.8.tar.bz2"
test -s "$MBED_ARCHIVE"
mkdir -p "$VERIFY_TMP/mbedtls"
tar -xjf "$MBED_ARCHIVE" -C "$VERIFY_TMP/mbedtls"
MBED_SHA256="$(find "$VERIFY_TMP/mbedtls" -type f -path '*/library/sha256.c' -print -quit)"
MBED_SHA512="$(find "$VERIFY_TMP/mbedtls" -type f -path '*/library/sha512.c' -print -quit)"
test -n "$MBED_SHA256" && test -n "$MBED_SHA512"
MBED_SRC="${MBED_SHA256%/library/sha256.c}"

# Reproduce the package's normal patch series before checking source content.
mbed_patches=(package/libs/mbedtls/patches/*.patch)
for patch_file in "${mbed_patches[@]}"; do
  [ -f "$patch_file" ] || continue
  patch --batch --forward -p1 -d "$MBED_SRC" < "$patch_file"
done
bash "$ROOT/scripts/verify-mbedtls-armv8.sh" \
  package/libs/mbedtls/Makefile \
  package/libs/mbedtls/Config.in \
  "$MBED_SRC/library/sha256.c" \
  "$MBED_SRC/library/sha512.c"

echo "===== DHCP UDP GRO and RTC configuration ====="
DHCP_SRC=$(find build_dir/target-* -type f -path '*/net/ipv4/udp_offload.c' -print -quit)
test -n "$DHCP_SRC"
bash "$ROOT/scripts/verify-dhcp-gro.sh" "$DHCP_SRC"
grep -Fqx '# CONFIG_RTC_HCTOSYS_TIME32_LIMIT is not set' target/linux/generic/config-6.18
grep -Fqx 'LINUX_VERSION-6.18 = .65' target/linux/generic/kernel-6.18
grep -Fqx 'LINUX_KERNEL_HASH-6.18.65 = c92606f956f09dc50b5a0e2af9e86763fce27ada1647de97f8d1ac8cfc95801d' target/linux/generic/kernel-6.18

echo "===== mac80211 namespace callback: one upstream implementation ====="
# The prepared backports source and both callback branches were already
# verified immediately after mac80211/prepare by verify-ath11k-patches.sh.
# target/linux/prepare may refresh staging, so do not repeat a lookup into
# that intermediate build_dir tree here. Verify the persistent source inputs.
WIPHY_PATCH="package/kernel/mac80211/patches/build/150-sysfs-backport.patch"
if ! grep -Fqx '+#if LINUX_VERSION_IS_GEQ(6,18,65)' "$WIPHY_PATCH"; then
  echo "::error::mac80211 150-sysfs-backport.patch does not select ns_common at Linux 6.18.65"
  grep -n -E 'LINUX_VERSION_IS_GEQ|wiphy_namespace|to_ns_common' "$WIPHY_PATCH" || true
  exit 1
fi
if [ -e "$ROOT/patches/mac80211/subsys/999-wiphy-namespace-ns-common-linux-6.18.patch" ]; then
  echo "::error::Duplicate local wiphy namespace patch is present; keep the single upstream compatibility patch"
  exit 1
fi
echo "::notice::6.18.65 namespace guard is pinned in the single upstream compatibility patch; staged source was checked in ath11k preflight."

echo "===== QoSmate PR #38 integration retained ====="
grep -Fq 'QOSMATE_BACKEND_VERSION=1.9.0' "$ROOT/scripts/prepare.sh"
grep -Fqx 'kmod-sched-fq-pie' "$ROOT/config/extra-packages.txt"
test -s "$ROOT/scripts/apply-qosmate-fq-pie.py"
test -s "$ROOT/scripts/verify-qosmate-fq-pie.sh"

echo "All consolidated backport source checks passed. No firmware, kernel, or OpenWrt host-tool compilation was performed by this script."
