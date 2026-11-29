#!/usr/bin/env bash
set -Eeuo pipefail

# Run from the prepared OpenWrt source tree:
#   bash ../scripts/verify-integrated-backports.sh ..

ROOT="${1:-..}"
ROOT="$(cd "$ROOT" && pwd)"
FEED="$PWD/feeds/packages"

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

echo "===== AdGuard Home 1.0.0 preserved version and hashes ====="
AGH_MK="$FEED/net/adguardhome/Makefile"
grep -Fqx 'PKG_VERSION:=1.0.0' "$AGH_MK"
grep -Fqx 'PKG_RELEASE:=2' "$AGH_MK"
grep -Fqx 'PKG_HASH:=fb7b67a40bcd81063cf0f7fbc5c27cd5ae71cc6434a4b5342885ebb3e51586d6' "$AGH_MK"
grep -Fqx 'FRONTEND_HASH:=70537426c7438ccce1f0997843676042bd01a7fa09cd5cd1a464bcb9e65152c5' "$AGH_MK"
test -s "$AGH_MK"
make package/feeds/packages/adguardhome/prepare V=s
AGH_DNS=$(find build_dir/target-* -type f -path '*/internal/dnsforward/dnsforward.go' -print -quit)
AGH_FILTER=$(find build_dir/target-* -type f -path '*/internal/filtering/filtering.go' -print -quit)
test -n "$AGH_DNS" && test -n "$AGH_FILTER"
bash "$ROOT/scripts/verify-adguardhome-backports.sh" "$AGH_DNS" "$AGH_FILTER"

echo "===== mbedTLS 3.6.8 ARMv8 acceleration ====="
make package/libs/mbedtls/prepare V=s
MBED_SHA256=$(find build_dir/target-* -type f -path '*/library/sha256.c' -print -quit)
MBED_SHA512=$(find build_dir/target-* -type f -path '*/library/sha512.c' -print -quit)
test -n "$MBED_SHA256" && test -n "$MBED_SHA512"
bash "$ROOT/scripts/verify-mbedtls-armv8.sh" package/libs/mbedtls/Makefile package/libs/mbedtls/Config.in "$MBED_SHA256" "$MBED_SHA512"

echo "===== DHCP UDP GRO and RTC configuration ====="
DHCP_SRC=$(find build_dir/target-* -type f -path '*/net/ipv4/udp_offload.c' -print -quit)
test -n "$DHCP_SRC"
bash "$ROOT/scripts/verify-dhcp-gro.sh" "$DHCP_SRC"
grep -Fqx '# CONFIG_RTC_HCTOSYS_TIME32_LIMIT is not set' target/linux/generic/config-6.18
grep -Fqx 'LINUX_VERSION-6.18 = .65' target/linux/generic/kernel-6.18
grep -Fqx 'LINUX_KERNEL_HASH-6.18.65 = c92606f956f09dc50b5a0e2af9e86763fce27ada1647de97f8d1ac8cfc95801d' target/linux/generic/kernel-6.18

echo "===== mac80211 namespace callback: one upstream implementation ====="
WIPHY_SRC=$(find build_dir/target-* -type f -path '*/backports-7.2/net/wireless/sysfs.c' -print -quit)
test -n "$WIPHY_SRC"
grep -Fq 'static const struct ns_common *wiphy_namespace' "$WIPHY_SRC"
grep -Fq 'return to_ns_common(wiphy_net(wiphy));' "$WIPHY_SRC"
grep -Fqx '+#if LINUX_VERSION_IS_GEQ(6,18,65)' package/kernel/mac80211/patches/build/150-sysfs-backport.patch
test ! -e "$ROOT/patches/mac80211/subsys/999-wiphy-namespace-ns-common-linux-6.18.patch"

echo "===== QoSmate PR #38 integration retained ====="
grep -Fq 'QOSMATE_BACKEND_VERSION=1.9.0' "$ROOT/scripts/prepare.sh"
grep -Fq 'qosmate-fq-pie' "$ROOT/config/extra-packages.txt"
test -s "$ROOT/scripts/apply-qosmate-fq-pie.py"
test -s "$ROOT/scripts/verify-qosmate-fq-pie.sh"

echo "All consolidated backport source checks passed. No firmware compilation was performed by this script."
