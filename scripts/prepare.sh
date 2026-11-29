#!/usr/bin/env bash
# Clone OpenWrt, merge the device-support PR, apply patches, set up feeds and .config.
# The experiment branch pins OpenWrt and JIDU PR SHAs to the known-good workflow baseline.
# CI cache validation rerun: keep both branch builds exercising the same cache layout.
# Run from anywhere; works relative to the repo root.
# Env: OPENWRT_REPO, OPENWRT_BRANCH, OPENWRT_COMMIT, PR_NUMBER, TARGET, SUBTARGET, EXPECTED_DEVICES, PACKAGES_COMMIT
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OPENWRT_REPO="${OPENWRT_REPO:-https://github.com/openwrt/openwrt.git}"
OPENWRT_BRANCH="${OPENWRT_BRANCH:-main}"
OPENWRT_COMMIT="${OPENWRT_COMMIT:-}"
PR_NUMBER="${PR_NUMBER:-}"
PR_COMMIT="${PR_COMMIT:-}"
PACKAGES_COMMIT="${PACKAGES_COMMIT:-}"
TARGET="${TARGET:-qualcommbe}"
SUBTARGET="${SUBTARGET:-ipq95xx}"

git config --global user.name "ci"
git config --global user.email "ci@localhost"
shopt -s nullglob

# Lint custom ath11k patch hunks before cloning feeds or compiling anything.
python3 "$ROOT/scripts/verify-patch-series.py" "$ROOT/patches/ath11k"

echo "::group::Clone OpenWrt"
rm -rf openwrt
git clone --branch "$OPENWRT_BRANCH" "$OPENWRT_REPO" openwrt
cd openwrt
if [ -n "$OPENWRT_COMMIT" ]; then
  echo "Checking out requested OpenWrt commit: $OPENWRT_COMMIT"
  git checkout --detach "$OPENWRT_COMMIT"
fi
UPSTREAM_SHA="$(git rev-parse HEAD)"
if [ -n "$OPENWRT_COMMIT" ] && [ "$UPSTREAM_SHA" != "$OPENWRT_COMMIT" ]; then
  echo "::error::OpenWrt checkout mismatch: expected $OPENWRT_COMMIT, got $UPSTREAM_SHA"
  exit 1
fi
PR_SHA=""
if [ -n "$PR_NUMBER" ]; then
  if [ -n "$PR_COMMIT" ]; then
    git fetch origin "$PR_COMMIT"
    PR_SHA="$(git rev-parse FETCH_HEAD)"
    if [ "$PR_SHA" != "$PR_COMMIT" ]; then
      echo "::error::Fetched JIDU support PR SHA does not match pinned baseline: expected $PR_COMMIT, got $PR_SHA"
      exit 1
    fi
  else
    git fetch origin "pull/$PR_NUMBER/head"
    PR_SHA="$(git rev-parse FETCH_HEAD)"
  fi
  git merge --no-edit FETCH_HEAD
fi
cat > "$ROOT/build-info.env" <<EOF
UPSTREAM_SHA=$UPSTREAM_SHA
PR_NUMBER=$PR_NUMBER
PR_SHA=$PR_SHA
PACKAGES_COMMIT=$PACKAGES_COMMIT
EOF
echo "::endgroup::"

echo "::group::Apply patches/openwrt"
for p in "$ROOT"/patches/openwrt/*.patch; do
  echo "Applying $p"
  git apply --check "$p"
  git apply "$p"
  git add -A
  git -c user.name="ci" -c user.email="ci@localhost" commit -m "Apply $(basename "$p" .patch)"
done

# Keep the kernel update explicit and fail during preparation if the version
# bump patch or its archive checksum is absent or changed unexpectedly.
KERNEL_VERSION_FILE="target/linux/generic/kernel-6.18"
if ! grep -qx 'LINUX_VERSION-6.18 = .65' "$KERNEL_VERSION_FILE" ||
   ! grep -qx 'LINUX_KERNEL_HASH-6.18.65 = c92606f956f09dc50b5a0e2af9e86763fce27ada1647de97f8d1ac8cfc95801d' "$KERNEL_VERSION_FILE"; then
  echo "::error::Linux 6.18.65 version/checksum validation failed"
  exit 1
fi
echo "::notice::Linux 6.18.65 source version and SHA256 verified"

if ! grep -Fqx '# CONFIG_RTC_HCTOSYS_TIME32_LIMIT is not set' target/linux/generic/config-6.18; then
  echo "::error::Explicit RTC_HCTOSYS_TIME32_LIMIT disabled setting is missing"
  exit 1
fi
DHCP_GRO_PATCH="target/linux/generic/hack-6.18/601-net-udp-keep-DHCP-out-of-GRO.patch"
if [ ! -s "$DHCP_GRO_PATCH" ] ||
   ! grep -Fq 'uh->dest == htons(67) || uh->dest == htons(68)' "$DHCP_GRO_PATCH"; then
  echo "::error::DHCP UDP-GRO exclusion patch is missing or malformed"
  exit 1
fi
MBEDTLS_MAKEFILE="package/libs/mbedtls/Makefile"
if ! grep -Fqx 'PKG_VERSION:=3.6.8' "$MBEDTLS_MAKEFILE" ||
   ! grep -Fqx 'PKG_RELEASE:=3' "$MBEDTLS_MAKEFILE" ||
   ! grep -Fq 'CONFIG_MBEDTLS_SHA256_USE_ARMV8_A_CRYPTO_IF_PRESENT' "$MBEDTLS_MAKEFILE" ||
   ! grep -Fq 'CONFIG_MBEDTLS_SHA512_USE_A64_CRYPTO_IF_PRESENT' "$MBEDTLS_MAKEFILE"; then
  echo "::error::Pinned mbedTLS 3.6.8 ARMv8 SHA acceleration integration is incomplete"
  exit 1
fi

# Linux stable v6.18.65 already contains the functional changes from these two
# OpenWrt backports. Re-applying them rejects every hunk against the newer
# stable source. Keep the distinct SMB signing and TCP netns-reference
# backports (502 and 503) below in OpenWrt's normal patch series.
KSMBD_BACKPORT_DIR="target/linux/generic/backport-6.18"
KSMBD_REDUNDANT_BACKPORTS=(
  "500-v6.19-ksmbd-server-avoid-busy-polling-in-accept-loop.patch"
  "504-v7.3-ksmbd-fix-listener-task-lifetime-on-netdev-events.patch"
)
for patch in "${KSMBD_REDUNDANT_BACKPORTS[@]}"; do
  path="$KSMBD_BACKPORT_DIR/$patch"
  if [ ! -s "$path" ]; then
    echo "::error::Expected upstream ksmbd backport is missing: $path"
    exit 1
  fi
  case "$patch" in
    500-*)
      subject="Subject: [PATCH] ksmbd: server: avoid busy polling in accept loop"
      ;;
    504-*)
      subject="Subject: [PATCH] ksmbd: fix listener task lifetime on netdev events"
      ;;
  esac
  if ! grep -Fqx "$subject" "$path"; then
    echo "::error::Unexpected content in upstream ksmbd patch: $path"
    exit 1
  fi
  rm -- "$path"
  echo "::notice::Skipping $patch; its changes are already present in Linux 6.18.65"
done

# Linux stable v6.18.65 also contains OpenWrt's 706-04 VLAN-ID
# flowtable fix (both hardware-accelerated and in-header VLAN parse paths).
# Skip only after confirming this exact patch and its expected subject.
NETFILTER_BACKPORT="target/linux/generic/backport-6.18/706-04-v7.3-netfilter-flowtable-use-the-vlan-id-not-the-full-tci.patch"
if [ ! -s "$NETFILTER_BACKPORT" ]; then
  echo "::error::Expected netfilter VLAN-ID backport is missing: $NETFILTER_BACKPORT"
  exit 1
fi
netfilter_subject=$(awk '
  /^Subject: / {
    sub(/^Subject: /, "")
    subject = $0
    in_subject = 1
    next
  }
  in_subject && /^[[:space:]]/ {
    sub(/^[[:space:]]+/, "")
    subject = subject " " $0
    next
  }
  in_subject {
    print subject
    exit
  }
  END {
    if (in_subject)
      print subject
  }
' "$NETFILTER_BACKPORT" | tail -n 1)
if [ "$netfilter_subject" != "[PATCH] netfilter: flowtable: use the vlan id, not the full tci, in the tuple key" ] ||
   ! grep -Fq 'tuple->encap[i].id = skb_vlan_tag_get_id(skb);' "$NETFILTER_BACKPORT" ||
   ! grep -Fq 'tuple->encap[i].id = ntohs(veth->h_vlan_TCI) & VLAN_VID_MASK;' "$NETFILTER_BACKPORT"; then
  echo "::error::Unexpected content in netfilter VLAN-ID backport; refusing to skip it"
  exit 1
fi
rm -- "$NETFILTER_BACKPORT"
echo "::notice::Skipping 706-04; Linux 6.18.65 already masks VLAN PCP bits in both flowtable tuple parse paths"

# The bridge BPDU-filter backport predates the current bridge_flags_bit
# enum. Rebase only its if_bridge.h declaration hunk onto the 6.18.65
# enum-based flags while preserving the remaining functional patch hunks.
BRIDGE_BPDU_PATCH="target/linux/generic/pending-6.18/710-bridge-add-knob-for-filtering-rx-tx-BPDU-pack.patch"
python3 - "$BRIDGE_BPDU_PATCH" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
data = path.read_text()

# Replace the complete old if_bridge.h diff section, not just its first
# few lines. The original hunk also carried context for BR_DEFAULT_AGEING_TIME;
# leaving that tail behind makes the rewritten hunk malformed and causes both
# new enum/macro hunks to be rejected by patch(1).
file_header = "--- a/include/linux/if_bridge.h\n+++ b/include/linux/if_bridge.h\n"
next_file = "--- a/net/bridge/br_forward.c\n"
if data.count(file_header) != 1 or data.count(next_file) != 1:
    raise SystemExit("Expected exactly one if_bridge.h patch section; refusing an unsafe rewrite")

start = data.index(file_header) + len(file_header)
end = data.index(next_file, start)
old_hunk = data[start:end]
expected_old_hunk = """@@ -61,6 +61,7 @@ struct br_ip_list {
 #define BR_PORT_LOCKED\t\tBIT(21)
 #define BR_PORT_MAB\t\tBIT(22)
 #define BR_NEIGH_VLAN_SUPPRESS\tBIT(23)
+#define BR_BPDU_FILTER\t\tBIT(24)
 
 #define BR_DEFAULT_AGEING_TIME\t(300 * HZ)
 
"""
if old_hunk != expected_old_hunk:
    raise SystemExit(
        "Unexpected legacy if_bridge.h hunk; refusing an unsafe rewrite: "
        + repr(old_hunk)
    )

new_hunks = """@@ -65,1 +65,2 @@
+\tBR_BPDU_FILTER_BIT,
 };
"""
data = data[:start] + new_hunks + data[end:]

# The bit is represented directly from the enum at each use site. This avoids
# a second header hunk and, unlike the old fixed BIT(24), follows the 6.18.65
# enum's actual position after BR_NEIGH_FORWARD_GRAT_BIT.
import re
data, use_count = re.subn(r"\bBR_BPDU_FILTER\b", "BIT(BR_BPDU_FILTER_BIT)", data)
if use_count != 9:
    raise SystemExit(f"Expected 9 BPDU flag use sites to rewrite, found {use_count}")

if data.count("@@ -65,1 +65,2 @@") != 1:
    raise SystemExit("Rewritten BPDU enum insertion hunk is missing or duplicated")
if "BIT(24)" in data or "struct br_ip_list {" in data[start:end + len(next_file)]:
    raise SystemExit("Legacy BPDU flag declaration remains after rewrite")

path.write_text(data)
PY
echo "::notice::Rebased BPDU filter onto the 6.18.65 enum and rewrote all 9 call sites to use its BIT mask"

# Linux stable v6.18.65 already contains ST1202 hardware blink support.
# Skip the older OpenWrt backport only after validating its exact subject and
# distinctive implementation markers; verify the prepared kernel source after
# the remaining target/linux patch series has completed.
ST1202_BACKPORT="target/linux/generic/pending-6.18/880-leds-st1202-add-hardware-accelerated-blink-support.patch"
if [ ! -s "$ST1202_BACKPORT" ]; then
  echo "::error::Expected ST1202 blink backport is missing: $ST1202_BACKPORT"
  exit 1
fi
if ! grep -Fqx 'Subject: [PATCH] leds: st1202: Add hardware-accelerated blink support' "$ST1202_BACKPORT" ||
   ! grep -Fq 'static int st1202_blink_set(' "$ST1202_BACKPORT" ||
   ! grep -Fq 'led->led_cdev.blink_set = st1202_blink_set;' "$ST1202_BACKPORT" ||
   ! grep -Fq 'ST1202_BLINK_DEFAULT_DELAY' "$ST1202_BACKPORT"; then
  echo "::error::Unexpected ST1202 blink patch contents; refusing to skip it"
  exit 1
fi
rm -- "$ST1202_BACKPORT"
echo "::notice::Skipping 880 ST1202 blink backport; Linux 6.18.65 already includes hardware blink support"

echo "::endgroup::"

echo "::group::Copy custom BDFs"
if [ -d "$ROOT/bdf" ]; then
  mkdir -p package/firmware/ipq-wifi/src
  cp -v "$ROOT"/bdf/* package/firmware/ipq-wifi/src/

  # The local BDF overlay changes the generated ipq-wifi package payload.
  # Bump its release so distinct board-data contents never share a version.
  IPQ_WIFI_MAKEFILE="package/firmware/ipq-wifi/Makefile"
  if ! grep -qx 'PKG_RELEASE:=2' "$IPQ_WIFI_MAKEFILE"; then
    echo "::error::Unexpected ipq-wifi PKG_RELEASE; review the local BDF package version bump"
    exit 1
  fi
  sed -i 's/^PKG_RELEASE:=2$/PKG_RELEASE:=3/' "$IPQ_WIFI_MAKEFILE"
  if ! grep -qx 'PKG_RELEASE:=3' "$IPQ_WIFI_MAKEFILE"; then
    echo "::error::Failed to bump ipq-wifi PKG_RELEASE for local BDF data"
    exit 1
  fi
fi
echo "::endgroup::"

echo "::group::Copy ath11k patches"
mkdir -p package/kernel/mac80211/patches/ath11k
for p in "$ROOT"/patches/ath11k/*.patch; do
  dest="package/kernel/mac80211/patches/ath11k/$(basename "$p")"
  if [ -e "$dest" ]; then
    echo "::error::Custom ath11k patch collides with upstream file: $dest"
    exit 1
  fi
  cp -v "$p" package/kernel/mac80211/patches/ath11k/
done
echo "::endgroup::"

echo "::group::Validate Linux 6.18.65 mac80211 namespace compatibility"
MAC80211_SYSFS_BACKPORT="package/kernel/mac80211/patches/build/150-sysfs-backport.patch"
if [ ! -s "$MAC80211_SYSFS_BACKPORT" ] ||
   ! grep -Fqx '+#if LINUX_VERSION_IS_GEQ(6,18,65)' "$MAC80211_SYSFS_BACKPORT"; then
  echo "::error::The upstream mac80211 sysfs backport must select ns_common for Linux 6.18.65"
  exit 1
fi
if compgen -G "$ROOT/patches/mac80211/subsys/*.patch" >/dev/null; then
  echo "::error::A custom subsystem namespace patch would duplicate upstream 150-sysfs-backport"
  exit 1
fi
echo "::notice::Using upstream 150-sysfs-backport namespace guard; no duplicate custom patch"
echo "::endgroup::"

echo "::group::Apply pinned iwinfo patches"
mkdir -p package/network/utils/iwinfo/patches
iwinfo_patches=( "$ROOT"/patches/iwinfo/*.patch )
if [ "${#iwinfo_patches[@]}" -eq 0 ]; then
  echo "::error::No pinned iwinfo patches found in $ROOT/patches/iwinfo"
  exit 1
fi
for p in "${iwinfo_patches[@]}"; do
  dest="package/network/utils/iwinfo/patches/$(basename "$p")"
  if [ -e "$dest" ]; then
    echo "::error::Pinned iwinfo patch collides with upstream file: $dest"
    exit 1
  fi
  cp -v "$p" "$dest"
done
echo "::endgroup::"

mkdir -p "$ROOT/cache/dl" "$ROOT/cache/ccache" "$ROOT/cache/npm"
ln -sfn "$ROOT/cache/dl" dl
ln -sfn "$ROOT/cache/ccache" .ccache
echo "max_size = 3.0G" > "$ROOT/cache/ccache/ccache.conf"

echo "::group::Feeds"
cp feeds.conf.default feeds.conf
for f in "$ROOT"/feeds.conf.default.d/*; do
  [ -f "$f" ] || continue
  echo "" >> feeds.conf
  cat "$f" >> feeds.conf
done
if [ -n "$PACKAGES_COMMIT" ]; then
  sed -i "s|^src-git packages .*|src-git packages https://git.openwrt.org/feed/packages.git^$PACKAGES_COMMIT|" feeds.conf
fi
./scripts/feeds update -a

# These mail patches intentionally omit Git blob index IDs.  Apply against
# the pinned feed checkout using exact context; --3way cannot synthesize a
# fake ancestor without those IDs and fails before trying the patch hunks.
for p in "$ROOT"/patches/packages/*.patch; do
  git -C feeds/packages am "$p"
done

./scripts/feeds install -a

echo "::group::Validate embedded services and Tailscale firewall defaults"
ADGUARDHOME_MAKEFILE="feeds/packages/net/adguardhome/Makefile"
TAILSCALE_MAKEFILE="feeds/packages/net/tailscale/Makefile"
TAILSCALE_CONF="feeds/packages/net/tailscale/files/tailscale.conf"
TAILSCALE_INIT="feeds/packages/net/tailscale/files/tailscale.init"

if [ ! -s "$ADGUARDHOME_MAKEFILE" ]; then
  echo "::error::OpenWrt AdGuard Home package recipe is missing"
  exit 1
fi
for expected in \
  'PKG_VERSION:=1.0.0' \
  'PKG_HASH:=fb7b67a40bcd81063cf0f7fbc5c27cd5ae71cc6434a4b5342885ebb3e51586d6' \
  'FRONTEND_HASH:=70537426c7438ccce1f0997843676042bd01a7fa09cd5cd1a464bcb9e65152c5' \
  'PKG_RELEASE:=2'; do
  if ! grep -Fqx "$expected" "$ADGUARDHOME_MAKEFILE"; then
    echo "::error::AdGuard Home 1.0.0 package pin/checksum mismatch: $expected"
    exit 1
  fi
done
if ! grep -Fq 'DEPENDS:=$(GO_ARCH_DEPENDS)' "$ADGUARDHOME_MAKEFILE" ||
   ! grep -Fq '$(call GoBinPackage,adguardhome)' "$ADGUARDHOME_MAKEFILE"; then
  echo "::error::AdGuard Home must be built as a target-architecture OpenWrt Go package"
  exit 1
fi

if [ ! -s "$TAILSCALE_MAKEFILE" ] || [ ! -s "$TAILSCALE_CONF" ] || [ ! -s "$TAILSCALE_INIT" ]; then
  echo "::error::Tailscale package, config, or init integration is missing"
  exit 1
fi
if ! grep -Fqx 'PKG_VERSION:=1.104.6' "$TAILSCALE_MAKEFILE" ||
   ! grep -Fqx 'PKG_RELEASE:=2' "$TAILSCALE_MAKEFILE" ||
   ! grep -Fqx 'PKG_HASH:=a6ea0771776ab9d3b93147cc221ad02f1b75073ce34380bb29d58b7df9863f44' "$TAILSCALE_MAKEFILE"; then
  echo "::error::Tailscale must retain 1.104.6 and its exact original source checksum (package release 2)"
  exit 1
fi
# OpenWrt's stock UCI config indents options with a tab; accept any normal
# leading/trailing whitespace while still requiring the nftables setting.
if ! grep -Eq "^[[:space:]]*option[[:space:]]+fw_mode[[:space:]]+'nftables'[[:space:]]*$" "$TAILSCALE_CONF"; then
  echo "::error::Tailscale config does not default to nftables firewall mode"
  exit 1
fi
if ! grep -Fq 'TS_DEBUG_FIREWALL_MODE="$fw_mode"' "$TAILSCALE_INIT" ||
   ! grep -Fq 'service_running || /usr/sbin/tailscaled --cleanup' "$TAILSCALE_INIT" ||
   ! grep -Fq 'procd_set_param file /usr/sbin/tailscaled' "$TAILSCALE_INIT" ||
   ! grep -Fq 'service_stopped() {' "$TAILSCALE_INIT" ||
   grep -Fq 'stop_service() {' "$TAILSCALE_INIT"; then
  echo "::error::Tailscale upgrade-safe init lifecycle fix or nftables mode validation failed"
  exit 1
fi

for patch in \
  feeds/packages/net/adguardhome/patches/100-dnsforward-release-lock-before-network-io.patch \
  feeds/packages/net/adguardhome/patches/101-filtering-remove-forced-free-os-memory.patch; do
  if [ ! -s "$patch" ]; then
    echo "::error::AdGuard Home 1.0.0 source backport is missing: $patch"
    exit 1
  fi
done

# Never add a rootfs overlay for /etc/config/firewall: a static image copy
# would replace the router's administrator-managed Tailscale zone/forwardings
# during sysupgrade. Keep that custom policy in the config-preserved overlay.
if [ -e "$ROOT/files/etc/config/firewall" ]; then
  echo "::error::Refusing a rootfs /etc/config/firewall overlay that could overwrite custom Tailscale firewall rules"
  exit 1
fi

adguardhome_version="$(sed -n 's/^PKG_VERSION:=//p' "$ADGUARDHOME_MAKEFILE" | head -n1)"
tailscale_version="$(sed -n 's/^PKG_VERSION:=//p' "$TAILSCALE_MAKEFILE" | head -n1)"
cat >> "$ROOT/build-info.env" <<EOF
ADGUARDHOME_VERSION=$adguardhome_version
ADGUARDHOME_DNS_LOCK_FIX=AdGuardTeam/AdGuardHome#8612
ADGUARDHOME_FILTER_RELOAD_FIX=AdGuardTeam/AdGuardHome#8590
TAILSCALE_VERSION=$tailscale_version
TAILSCALE_UPGRADE_LIFECYCLE_FIX=openwrt/packages#30728
KERNEL_DHCP_UDP_GRO_FIX=openwrt/openwrt#26492
MBEDTLS_ARMV8_SHA_ACCELERATION=openwrt/openwrt#25579
KERNEL_NAMESPACE_RTC_RECONCILIATION=openwrt/openwrt#26893
QOSMATE_PR38_FQ_PIE=retained
QOSMATE_BACKEND_VERSION=1.9.0
QOSMATE_LUCI_VERSION=1.9.0
QOSMATE_LUCI_VERSION=1.9.0
EOF
echo "::notice::AdGuard Home $adguardhome_version, Tailscale $tailscale_version (nftables mode), and QoSmate v1.9.0 package pins verified"
echo "::endgroup::"
echo "::endgroup::"

echo "::group::Build UnTangled 0.1.12 package"
UNTANGLED_DIR="$ROOT/cache/untangled"
rm -rf "$UNTANGLED_DIR"
git clone --depth 1 --branch v0.1.12 https://github.com/bidhata/untangled.git "$UNTANGLED_DIR"
(
  cd "$UNTANGLED_DIR"
  npm ci --prefer-offline --cache "$ROOT/cache/npm"
  npm run build
)
mkdir -p package/untangled
cp -a "$UNTANGLED_DIR/openwrt/Makefile" package/untangled/
cp -a "$UNTANGLED_DIR/openwrt/files" "$UNTANGLED_DIR/openwrt/files-mesh" package/untangled/
sed -i 's/^PKG_VERSION:=0.1.0$/PKG_VERSION:=0.1.12/' package/untangled/Makefile
mkdir -p package/untangled/files/www/untangled
cp -a "$UNTANGLED_DIR/dist/." package/untangled/files/www/untangled/
echo "::endgroup::"

echo "::group::Add pinned QoSmate backend and LuCI frontend"
QOSMATE_BACKEND_SHA="ad5ef37a6b38b651849eccb33670a5398e06c876"
QOSMATE_LUCI_SHA="f37bc15498f7cbe3cd2cb912d1133551c9a5a738"
if [ -e package/qosmate ] || [ -e package/luci-app-qosmate ]; then
  echo "::error::QoSmate package directories already exist; refusing to overwrite an upstream/feed package"
  exit 1
fi
git clone --depth 1 --branch v1.9.0 https://github.com/hudra0/qosmate.git package/qosmate
git clone --depth 1 --branch v1.9.0 https://github.com/hudra0/luci-app-qosmate.git package/luci-app-qosmate
backend_sha="$(git -C package/qosmate rev-parse HEAD)"
luci_sha="$(git -C package/luci-app-qosmate rev-parse HEAD)"
if [ "$backend_sha" != "$QOSMATE_BACKEND_SHA" ] || [ "$luci_sha" != "$QOSMATE_LUCI_SHA" ]; then
  echo "::error::QoSmate v1.9.0 source pin mismatch (backend=$backend_sha LuCI=$luci_sha)"
  exit 1
fi
if [ ! -s package/qosmate/Makefile ] || [ ! -s package/luci-app-qosmate/Makefile ] ||
   [ ! -s package/luci-app-qosmate/root/usr/libexec/rpcd/luci.qosmate_stats ]; then
  echo "::error::QoSmate backend/LuCI Makefile or statistics RPC helper is missing"
  exit 1
fi

# Apply the firmware-persistent JIDU QoSmate marking fixes to the exact pinned
# backend source. Keep the upstream source pin unchanged and apply our patch
# only after verifying that pinned commit.
QOSMATE_CLASSIFICATION_PATCH="$ROOT/patches/qosmate/0001-preserve-ct-marks-and-classify-router-output.patch"
if [ ! -s "$QOSMATE_CLASSIFICATION_PATCH" ]; then
  echo "::error::Pinned QoSmate classification patch is missing"
  exit 1
fi
git -C package/qosmate apply --check "$QOSMATE_CLASSIFICATION_PATCH"
git -C package/qosmate apply "$QOSMATE_CLASSIFICATION_PATCH"
bash "$ROOT/scripts/verify-qosmate-classification.sh" package/qosmate/etc/qosmate.sh
QOSMATE_CLASSIFICATION_PATCH_SHA="$(sha256sum "$QOSMATE_CLASSIFICATION_PATCH" | awk '{print $1}')"
echo "::notice::Applied and verified JIDU QoSmate mark-preservation and router-output classification patch ($QOSMATE_CLASSIFICATION_PATCH_SHA)"

# Upstream v1.9.0 ships the luci.qosmate_stats RPC helper and its statistics
# view, but the package Makefile omits installing that helper. Install it as
# part of the package and bump the local package release for this packaging fix.
python3 - <<'PY'
from pathlib import Path
makefile = Path("package/luci-app-qosmate/Makefile")
data = makefile.read_bytes()
install = b"\t$(INSTALL_BIN) ./root/usr/libexec/rpcd/luci.qosmate $(1)/usr/libexec/rpcd/"
if data.count(install) != 1:
    raise SystemExit("Expected exactly one luci.qosmate RPC install line")
if b"luci.qosmate_stats" in data:
    raise SystemExit("QoSmate statistics RPC helper is already referenced in the package Makefile")
newline = bytes((13, 10)) if bytes((13, 10)) in data else bytes((10,))
data = data.replace(install, install + newline +
    b"\t$(INSTALL_BIN) ./root/usr/libexec/rpcd/luci.qosmate_stats $(1)/usr/libexec/rpcd/", 1)
release = b"PKG_RELEASE:=1"
if data.count(release) != 1:
    raise SystemExit("Expected exactly one PKG_RELEASE:=1 in luci-app-qosmate Makefile")
data = data.replace(release, b"PKG_RELEASE:=2", 1)
makefile.write_bytes(data)
PY
if ! grep -Fq 'luci.qosmate_stats $(1)/usr/libexec/rpcd/' package/luci-app-qosmate/Makefile; then
  echo "::error::QoSmate statistics RPC helper is not installed by the LuCI package"
  exit 1
fi

python3 "$ROOT/scripts/apply-qosmate-fq-pie.py" package/qosmate package/luci-app-qosmate
QOSMATE_FQ_PIE_PATCH_SHA="$(sha256sum "$ROOT/scripts/apply-qosmate-fq-pie.py" | awk '{print $1}')"

cat >> "$ROOT/build-info.env" <<EOF
QOSMATE_BACKEND_SHA=$backend_sha
QOSMATE_LUCI_SHA=$luci_sha
QOSMATE_CLASSIFICATION_PATCH_SHA=$QOSMATE_CLASSIFICATION_PATCH_SHA
QOSMATE_FQ_PIE_PATCH_SHA=$QOSMATE_FQ_PIE_PATCH_SHA
EOF
echo "::notice::QoSmate v1.9.0 backend/LuCI pinned with optional FQ-PIE integration ($backend_sha / $luci_sha)"
echo "::endgroup::"

if [ -d "$ROOT/files" ]; then
  cp -r "$ROOT/files" files
fi

echo "::group::Config"
: > .config
cat "$ROOT/config/base.diffconfig" >> .config
if [ -f "$ROOT/config/extra-packages.txt" ]; then
  awk '
    /^[[:space:]]*(#|$)/ { next }
    {
      p = $1
      if (substr(p, 1, 1) == "-") print "# CONFIG_PACKAGE_" substr(p, 2) " is not set"
      else                        print "CONFIG_PACKAGE_" p "=y"
    }
  ' "$ROOT/config/extra-packages.txt" >> .config
fi

# OpenWrt's CCACHE option depends on DEVEL. Without CONFIG_DEVEL, make defconfig
# silently removes CONFIG_CCACHE and the build runs without compiler caching.
cat >> .config <<'EOF'
CONFIG_DEVEL=y
CONFIG_CCACHE=y
CONFIG_VERSION_DIST="OpenWrt (unofficial)"
EOF

make defconfig

# Fail before source compilation if Kconfig drops either required cache option.
for symbol in CONFIG_DEVEL CONFIG_CCACHE; do
  if ! grep -qx "${symbol}=y" .config; then
    echo "::error::${symbol} was not retained by make defconfig; compiler caching would be disabled"
    exit 1
  fi
done

bash "$ROOT/scripts/verify-qosmate-fq-pie.sh" package/qosmate package/luci-app-qosmate .config

if [ -n "${EXPECTED_DEVICES:-}" ]; then
  n=$(grep -cE "^CONFIG_TARGET_DEVICE_${TARGET}_${SUBTARGET}_DEVICE_.*=y" .config || true)
  if [ "$n" -ne "$EXPECTED_DEVICES" ]; then
    echo "::error::Expected $EXPECTED_DEVICES device profiles enabled, found $n"
    exit 1
  fi
fi

echo "::endgroup::"

# Validate the JIDU6611-specific calibration and wireless driver chain before compiling.
IMAGE_MK="target/linux/${TARGET}/image/${SUBTARGET}.mk"
JIDU_DTS="target/linux/qualcommbe/dts/ipq9554-jiorouter-ax6000-jidu6611.dts"
JIDU_COMMON_DTS="target/linux/qualcommbe/dts/ipq9554-jiorouter-ax6000-jidu6j11.dtsi"
BDF_NAME="board-jiorouter_ax6000-jidu6j11.ipq9574"
QCN_BDF_NAME="board-jiorouter_ax6000-jidu6j11.qcn9074"

for path in "$IMAGE_MK" "$JIDU_DTS" "$JIDU_COMMON_DTS" \
            "package/kernel/mac80211/ath.mk" \
            "package/kernel/linux/modules/netsupport.mk" \
            "package/firmware/ipq-wifi/Makefile"; do
  if [ ! -s "$path" ]; then
    echo "::error::Required JIDU build source is missing: $path"
    exit 1
  fi
done

for pkg in kmod-ath11k-ahb kmod-ath11k-pci ath11k-firmware-ipq9574 \
           ath11k-firmware-qcn9074 ipq-wifi-jiorouter_ax6000-jidu6j11; do
  if ! grep -Fq "$pkg" "$IMAGE_MK"; then
    echo "::error::JIDU image profile is missing required wireless component: $pkg"
    exit 1
  fi
done

# Every SKU must select its own calibration variant in both radio nodes.
for sku in 6111 6411 6611 6711 6811 6911; do
  variant="JIDU${sku}"
  sku_dts="target/linux/qualcommbe/dts/ipq9554-jiorouter-ax6000-jidu${sku}.dts"
  if [ ! -s "$sku_dts" ]; then
    echo "::error::Missing JIDU${sku} device tree: $sku_dts"
    exit 1
  fi
  if [ "$(grep -Fc "qcom,ath11k-calibration-variant = \"${variant}\";" "$sku_dts")" -ne 2 ] ||
     ! grep -Fq "compatible = \"jiorouter,ax6000-jidu${sku}\"" "$sku_dts"; then
    echo "::error::JIDU${sku} DTS must select ${variant} for both AHB and PCI radios"
    exit 1
  fi
  if ! grep -Fq "define Device/jiorouter_ax6000-jidu${sku}" "$IMAGE_MK" ||
     ! grep -Fq "DEVICE_VARIANT := ${variant}" "$IMAGE_MK" ||
     ! grep -Fq "TARGET_DEVICES += jiorouter_ax6000-jidu${sku}" "$IMAGE_MK"; then
    echo "::error::JIDU${sku} image profile is incomplete or missing its matching variant"
    exit 1
  fi
done

for item in 'label = "0:ART";' 'label = "0:BDF";' \
            'cal_ahb: calibration@1000' 'reg = <0x1000 0x20000>;' \
            'cal_pci: calibration@4c000' 'reg = <0x4c000 0x20000>;'; do
  if ! grep -Fq "$item" "$JIDU_COMMON_DTS"; then
    echo "::error::JIDU common DTS is missing required calibration/partition item: $item"
    exit 1
  fi
done

if [ ! -s "$ROOT/bdf/$BDF_NAME" ] ||
   [ ! -s "package/firmware/ipq-wifi/src/$BDF_NAME" ] ||
   ! grep -Fq 'jiorouter_ax6000-jidu6j11' package/firmware/ipq-wifi/Makefile; then
  echo "::error::JIDU IPQ9574 board data is missing or not registered in ipq-wifi"
  exit 1
fi

if [ ! -s "$ROOT/bdf/$QCN_BDF_NAME" ] ||
   [ ! -s "package/firmware/ipq-wifi/src/$QCN_BDF_NAME" ] ||
   ! grep -Fq 'qcn9074' package/firmware/ipq-wifi/Makefile; then
  echo "::error::JIDU QCN9074 board data is missing or not supported by ipq-wifi"
  exit 1
fi

# The current JIDU6J11 device-support PR already enables the shared Q6
# reservation used by its integrated WCSS radio; no local duplicate DTS patch
# should be needed.
if ! grep -A2 -F '&q6_region {' "$JIDU_COMMON_DTS" | grep -Fq 'status = "okay";'; then
  echo "::error::JIDU Q6 reserved-memory region is not enabled in the common DTS"
  exit 1
fi

if ! grep -Fq 'DEPENDS+= @PCI_SUPPORT +kmod-qrtr-mhi +kmod-ath11k' package/kernel/mac80211/ath.mk ||
   ! grep -Fq 'DEPENDS:=+kmod-mhi-bus +kmod-qrtr' package/kernel/linux/modules/netsupport.mk; then
  echo "::error::ath11k PCI / QRTR / MHI dependency chain changed; review it before building"
  exit 1
fi

echo "::notice::JIDU6611 DTS, ART calibration cells, BDF, AHB/PCI drivers and MHI dependency chain verified"

# In UCODE mode, wifi-scripts owns /usr/bin/iwinfo and provides the CLI.
# The legacy iwinfo package must not be selected as it would install the same path.
if grep -qx 'CONFIG_WIFI_SCRIPTS_UCODE=y' .config &&
   grep -qx 'CONFIG_PACKAGE_iwinfo=y' .config; then
  echo "::error::iwinfo CLI package conflicts with wifi-scripts UCODE command; keep -iwinfo in extra-packages.txt"
  exit 1
fi

# Fail early if make defconfig silently drops a package required by this router.
REQUIRED_PACKAGES="
adguardhome tailscale untangled-full
etherwake luci-app-wol
kmod-fs-btrfs btrfs-progs
qosmate luci-app-qosmate tc-full ip-full
kmod-sched kmod-sched-core kmod-sched-cake kmod-sched-ctinfo
kmod-sched-red kmod-netem kmod-veth kmod-ifb
luci-lib-jsonc lua jq coreutils-sleep
kmod-wireguard kmod-tun
kmod-hwmon-pwmfan kmod-hid kmod-nf-nat6 kmod-ip6tables tcpdump
"
for pkg in $REQUIRED_PACKAGES; do
  if ! grep -qx "CONFIG_PACKAGE_${pkg}=y" .config; then
    echo "::error::Required package was not selected after make defconfig: $pkg"
    exit 1
  fi
done

# Every explicitly requested extra package must survive make defconfig.
while read -r pkg _; do
  case "$pkg" in
    ""|\#*) continue ;;
    -*) continue ;;
  esac
  if ! grep -qx "CONFIG_PACKAGE_${pkg}=y" .config; then
    echo "::error::Extra package was not selected after make defconfig: $pkg"
    exit 1
  fi
done < "$ROOT/config/extra-packages.txt"

for sku in 6111 6411 6611 6711 6811 6911; do
  profile="CONFIG_TARGET_DEVICE_${TARGET}_${SUBTARGET}_DEVICE_jiorouter_ax6000-jidu${sku}=y"
  if ! grep -qx "$profile" .config; then
    echo "::error::JIDU SKU profile was not selected: $sku"
    exit 1
  fi
done
echo "::endgroup::"
