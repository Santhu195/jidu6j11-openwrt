#!/usr/bin/env bash
# Clone OpenWrt, merge the device-support PR, apply patches, set up feeds and .config.
# Run from anywhere; works relative to the repo root.
# Env: OPENWRT_REPO, OPENWRT_BRANCH, PR_NUMBER, EXTRA_PRS, TARGET, SUBTARGET, EXPECTED_DEVICES
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OPENWRT_REPO="${OPENWRT_REPO:-https://github.com/openwrt/openwrt.git}"
OPENWRT_BRANCH="${OPENWRT_BRANCH:-main}"
PR_NUMBER="${PR_NUMBER:-}"
EXTRA_PRS="${EXTRA_PRS:-}"
IWINFO_PRS="${IWINFO_PRS:-}"
TARGET="${TARGET:-qualcommbe}"
SUBTARGET="${SUBTARGET:-ipq95xx}"
SKUS="${SKUS:-6111 6411 6611 6711 6811 6911}"

git config --global user.name "ci"
git config --global user.email "ci@localhost"
shopt -s nullglob

echo "::group::Clone OpenWrt"
rm -rf openwrt
git clone --branch "$OPENWRT_BRANCH" "$OPENWRT_REPO" openwrt
cd openwrt
UPSTREAM_SHA="$(git rev-parse HEAD)"
PR_SHA=""
if [ -n "$PR_NUMBER" ]; then
  git fetch origin "pull/$PR_NUMBER/head"
  PR_SHA="$(git rev-parse FETCH_HEAD)"
  git merge --no-edit FETCH_HEAD
fi

EXTRA_PR_SHAS=""
for n in $EXTRA_PRS; do
  if [[ ! "$n" =~ ^[0-9]+$ ]]; then
    echo "::error::Invalid extra OpenWrt PR number: $n"
    exit 1
  fi
  echo "Merging additional OpenWrt PR #$n"
  git fetch origin "pull/$n/head"
  sha="$(git rev-parse FETCH_HEAD)"
  if ! git merge --no-edit FETCH_HEAD; then
    if [ "$n" != "27039" ]; then
      echo "::error::Extra OpenWrt PR #$n has merge conflicts; no automatic resolution is defined"
      exit 1
    fi

    # PR #27039 only refreshes hunk offsets in these unrelated target patches.
    # Keep current OpenWrt main's versions, but only after proving the PR
    # versions differ solely in numeric unified-diff hunk coordinates.
    mapfile -t conflicts < <(git diff --name-only --diff-filter=U)
    if [ "${#conflicts[@]}" -eq 0 ]; then
      echo "::error::PR #27039 merge failed without identifiable conflict files"
      exit 1
    fi

    for path in "${conflicts[@]}"; do
      case "$path" in
        target/linux/ath79/patches-6.18/900-unaligned_access_hacks.patch|\
        target/linux/generic/hack-6.18/721-net-add-packet-mangeling.patch|\
        target/linux/ipq40xx/patches-6.18/701-net-dsa-add-out-of-band-tagging-protocol.patch)
          ;;
        *)
          echo "::error::Unexpected PR #27039 merge conflict: $path"
          exit 1
          ;;
      esac

      if ! diff -u \
        <(git show "HEAD:$path" | sed -E 's/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/@@ HUNK_OFFSETS_NORMALIZED @@/') \
        <(git show "FETCH_HEAD:$path" | sed -E 's/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/@@ HUNK_OFFSETS_NORMALIZED @@/') \
        >/dev/null; then
        echo "::error::PR #27039 changes more than hunk offsets in $path; refusing automatic resolution"
        exit 1
      fi

      echo "Keeping current OpenWrt main version for offset-only PR #27039 conflict: $path"
      git checkout --ours -- "$path"
      git add -- "$path"
    done

    if [ -n "$(git diff --name-only --diff-filter=U)" ]; then
      echo "::error::Unresolved merge conflicts remain after PR #27039 offset-only resolution"
      exit 1
    fi
    git commit --no-edit
  fi
  EXTRA_PR_SHAS="$EXTRA_PR_SHAS $n:$sha"
done

cat > "$ROOT/build-info.env" <<EOF
UPSTREAM_SHA=$UPSTREAM_SHA
PR_NUMBER=$PR_NUMBER
PR_SHA=$PR_SHA
EXTRA_PRS="$EXTRA_PRS"
EXTRA_PR_SHAS="$EXTRA_PR_SHAS"
IWINFO_PRS="$IWINFO_PRS"
EOF
echo "::endgroup::"

echo "::group::Apply patches/openwrt"
for p in "$ROOT"/patches/openwrt/*.patch; do
  echo "Applying $p"
  git am --3way "$p"
done
echo "::endgroup::"

# Overlay only new files or byte-identical files. Never overwrite an upstream
# file silently: a collision usually means a patch is stale or targets changed.
copy_overlay_tree() {
  local source_root="$1" destination_root="$2" label="$3"
  [ -d "$source_root" ] || return 0
  mkdir -p "$destination_root"
  while IFS= read -r -d '' source_file; do
    local relative_path destination_file
    relative_path="${source_file#"$source_root"/}"
    destination_file="$destination_root/$relative_path"
    mkdir -p "$(dirname "$destination_file")"
    if [ -e "$destination_file" ] || [ -L "$destination_file" ]; then
      if [ -f "$destination_file" ] && cmp -s "$source_file" "$destination_file"; then
        echo "Identical overlay file retained: $label/$relative_path"
        continue
      fi
      echo "::error::Overlay collision ($label): $relative_path already exists with different content"
      return 1
    fi
    cp -p "$source_file" "$destination_file"
    echo "Added overlay file: $label/$relative_path"
  done < <(find "$source_root" -type f -print0)
}

echo "::group::Copy custom BDFs (collision-safe)"
copy_overlay_tree "$ROOT/bdf" package/firmware/ipq-wifi/src "bdf"

# ipq-wifi selects files by the exact per-device stem board-<device-name>.*.
# The custom containers include all six JIDU calibration variants. Stage
# byte-identical copies under each SKU selector; never rewrite the RF data.
read -r -a JIDU_SKUS <<< "$SKUS"
if [ "${#JIDU_SKUS[@]}" -ne 6 ]; then
  echo "::error::Expected exactly six JioRouter SKUs, got ${#JIDU_SKUS[@]}"
  exit 1
fi
for suffix in ipq9574 qcn9074; do
  source_file="$ROOT/bdf/board-jiorouter_ax6000-jidu6j11.$suffix"
  if [ ! -s "$source_file" ]; then
    echo "::error::Missing or empty custom JioRouter BDF source: $source_file"
    exit 1
  fi
  for sku in "${JIDU_SKUS[@]}"; do
    case "$sku" in
      6111|6411|6611|6711|6811|6911) ;;
      *)
        echo "::error::Unexpected JioRouter SKU in BDF staging: $sku"
        exit 1
        ;;
    esac
    if ! grep -aFq "variant=JIDU${sku}m" "$source_file"; then
      echo "::error::Custom $suffix BDF does not contain calibration variant JIDU${sku}"
      exit 1
    fi
    target_file="package/firmware/ipq-wifi/src/board-jiorouter_ax6000-jidu${sku}.$suffix"
    if [ -e "$target_file" ]; then
      if ! cmp -s "$source_file" "$target_file"; then
        echo "::error::Conflicting per-SKU BDF already exists: $target_file"
        exit 1
      fi
    else
      cp -p "$source_file" "$target_file"
    fi
    echo "Staged $target_file (contains JIDU${sku} calibration data)"
  done
done
echo "::endgroup::"

echo "::group::Copy kernel/device overlays (collision-safe)"
copy_overlay_tree "$ROOT/tree" . "tree"
echo "::endgroup::"

# Apply the single CAKE_MQ profile selected for this JIDU6611 integration image.
bash "$ROOT/scripts/apply-cake-mq-stage.sh"

echo "::group::Copy ath11k patches (collision-safe)"
copy_overlay_tree "$ROOT/patches/ath11k" package/kernel/mac80211/patches/ath11k "ath11k"
echo "::endgroup::"


echo "::group::Apply open iwinfo PRs"
# Keep selected iwinfo backports tracked, but do not reapply a change that
# is already present in the exact upstream source revision pinned by OpenWrt.
for n in $IWINFO_PRS; do
  if [[ ! "$n" =~ ^[0-9]+$ ]]; then
    echo "::error::Invalid iwinfo PR number: $n"
    exit 1
  fi

  need_patch=1
  if [ "$n" = "51" ]; then
    iwinfo_makefile="package/network/utils/iwinfo/Makefile"
    if [ ! -f "$iwinfo_makefile" ]; then
      echo "::error::Cannot verify iwinfo PR #51: $iwinfo_makefile is missing"
      exit 1
    fi
    iwinfo_source_version="$(sed -n 's/^PKG_SOURCE_VERSION:=//p' "$iwinfo_makefile" | head -n1)"
    if [[ ! "$iwinfo_source_version" =~ ^[0-9a-f]{40}$ ]]; then
      echo "::error::Cannot verify iwinfo PR #51: invalid upstream PKG_SOURCE_VERSION"
      exit 1
    fi
    iwinfo_devices="$(mktemp)"
    if ! curl -fsSL --retry 3 "https://raw.githubusercontent.com/openwrt/iwinfo/$iwinfo_source_version/devices.txt" -o "$iwinfo_devices"; then
      rm -f "$iwinfo_devices"
      echo "::error::Cannot inspect pinned iwinfo source $iwinfo_source_version"
      exit 1
    fi
    if grep -Fq '"qcom,ipq9574-wifi"' "$iwinfo_devices"; then
      echo "iwinfo PR #51 is already upstream in $iwinfo_source_version; skipping duplicate patch"
      need_patch=0
    else
      echo "iwinfo PR #51 is not in pinned source $iwinfo_source_version; applying its backport"
    fi
    rm -f "$iwinfo_devices"

    printf 'IWINFO_SOURCE_VERSION=%s\n' "$iwinfo_source_version" >> "$ROOT/build-info.env"
    if [ "$need_patch" -eq 0 ]; then
      printf 'IWINFO_IPQ9574_DEVICE_ID_SOURCE=upstream\n' >> "$ROOT/build-info.env"
    fi
  fi

  if [ "$need_patch" -eq 1 ]; then
    mkdir -p package/network/utils/iwinfo/patches
    echo "Fetching iwinfo PR #$n"
    iwinfo_patch="package/network/utils/iwinfo/patches/900-iwinfo-pr-$n.patch"
    curl -fsSL --retry 3 "https://github.com/openwrt/iwinfo/pull/$n.patch" -o "$iwinfo_patch"
    if [ "$n" = "51" ]; then
      grep -Fq '"qcom,ipq9574-wifi"' "$iwinfo_patch" || {
        echo "::error::iwinfo PR #51 backport does not contain qcom,ipq9574-wifi"
        exit 1
      }
      printf 'IWINFO_IPQ9574_DEVICE_ID_SOURCE=backport\n' >> "$ROOT/build-info.env"
    fi
  fi
done
echo "::endgroup::"

echo "::group::Fetch pinned standalone QoSmate packages"
PINS_FILE="$ROOT/config/external-package-pins.env"
if [ ! -f "$PINS_FILE" ]; then
  echo "::error::Pinned external package revision file missing: $PINS_FILE"
  exit 1
fi
# This file contains only simple KEY=value assignments maintained in this repository.
# shellcheck disable=SC1090
. "$PINS_FILE"

clone_pinned_package() {
  local name="$1" repository="$2" commit="$3" destination="$4"
  if [[ ! "$commit" =~ ^[0-9a-f]{40}$ ]]; then
    echo "::error::$name is not pinned to a full 40-character commit SHA"
    return 1
  fi
  if [ -e "$destination" ] || [ -L "$destination" ]; then
    echo "::error::Refusing to replace existing OpenWrt package path: $destination"
    return 1
  fi
  mkdir -p "$destination"
  git -C "$destination" init -q
  git -C "$destination" remote add origin "$repository"
  git -C "$destination" fetch --depth=1 origin "$commit"
  git -C "$destination" checkout --detach FETCH_HEAD
  local actual
  actual="$(git -C "$destination" rev-parse HEAD)"
  if [ "$actual" != "$commit" ]; then
    echo "::error::$name checkout mismatch: expected $commit, got $actual"
    return 1
  fi
  echo "$name pinned at $actual"
}

clone_pinned_package "QoSmate backend" "$QOSMATE_REPO" "$QOSMATE_COMMIT" package/qosmate
clone_pinned_package "QoSmate LuCI frontend" "$QOSMATE_LUCI_REPO" "$QOSMATE_LUCI_COMMIT" package/luci-app-qosmate

for p in "$ROOT"/patches/qosmate/*.patch; do
  [ -f "$p" ] || continue
  echo "Applying $p to package/qosmate"
  git -C package/qosmate apply --check "$p"
  git -C package/qosmate apply "$p"
done
echo "::endgroup::"

# Persistent dirs restored/saved by actions/cache
mkdir -p "$ROOT/cache/dl" "$ROOT/cache/ccache"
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
./scripts/feeds update -a

# Backport package-feed fixes only when they are not already present upstream.
# Unexpected feed versions stop the build so changes can be reviewed.
PACKAGES_UPSTREAM_SHA="$(git -C feeds/packages rev-parse HEAD)"
printf 'PACKAGES_UPSTREAM_SHA=%s\n' "$PACKAGES_UPSTREAM_SHA" >> "$ROOT/build-info.env"

for p in "$ROOT"/patches/packages/*.patch; do
  patch_name="$(basename "$p")"
  case "$patch_name" in
    0001-adguardhome-1.0.2.patch)
      adguard_makefile="feeds/packages/net/adguardhome/Makefile"
      if grep -Fxq 'PKG_VERSION:=1.0.2' "$adguard_makefile" &&
         grep -Fxq 'PKG_HASH:=9d50be5eec8527b6fe4cdb62f7e9a7329964698625056688cb2ab5daab6cc29b' "$adguard_makefile" &&
         grep -Fxq 'FRONTEND_HASH:=aac615d53d86b821038937614b1746193fb1e7a92eb1a11943580476d9a16c92' "$adguard_makefile"; then
        echo "AdGuard Home 1.0.2 already present; skip duplicate patch"
        continue
      fi
      if ! grep -Fxq 'PKG_VERSION:=1.0.1' "$adguard_makefile"; then
        echo "::error::Unexpected AdGuard Home feed version; review the 1.0.2 patch"
        exit 1
      fi
      ;;
    0002-tailscale-upgrade-cleanup.patch)
      tailscale_makefile="feeds/packages/net/tailscale/Makefile"
      tailscale_init="feeds/packages/net/tailscale/files/tailscale.init"
      if grep -Fxq 'PKG_VERSION:=1.106.4' "$tailscale_makefile" &&
         grep -Fxq 'PKG_RELEASE:=2' "$tailscale_makefile" &&
         grep -Fq 'service_running || /usr/sbin/tailscaled --cleanup' "$tailscale_init" &&
         grep -Fq 'procd_set_param file /usr/sbin/tailscaled' "$tailscale_init" &&
         grep -Fq 'service_stopped()' "$tailscale_init"; then
        echo "Tailscale 1.106.4 upgrade fix already present; skip duplicate patch"
        continue
      fi
      if ! grep -Fxq 'PKG_VERSION:=1.106.4' "$tailscale_makefile" ||
         ! grep -Fxq 'PKG_RELEASE:=1' "$tailscale_makefile"; then
        echo "::error::Unexpected Tailscale feed version/release; review the upgrade patch"
        exit 1
      fi
      ;;
    0003-usteer-monitor-pcap-result-checks.patch)
      usteer_makefile="feeds/packages/net/usteer/Makefile"
      usteer_pcap_patch="feeds/packages/net/usteer/patches/100-monitor-check-pcap-results.patch"
      if ! grep -Fxq 'PKG_SOURCE_DATE:=2026-05-19' "$usteer_makefile" ||
         ! grep -Fxq 'PKG_SOURCE_VERSION:=7532e1252fb937fe34b6da05e86fd34babd91ef5' "$usteer_makefile"; then
        echo "::error::Unexpected usteer source revision; review the libpcap return-value patch against the new source"
        exit 1
      fi
      if [ -e "$usteer_pcap_patch" ]; then
        if grep -Fq 'pcap_compile(pcap, &fp' "$usteer_pcap_patch" &&
           grep -Fq 'ret = pcap_setfilter(pcap, &fp);' "$usteer_pcap_patch" &&
           grep -Fq 'ret = pcap_loop(pcap, 0, recv_packet, NULL);' "$usteer_pcap_patch"; then
          echo "usteer libpcap return-value patch already present; skip duplicate"
          continue
        fi
        echo "::error::Conflicting usteer libpcap patch already exists"
        exit 1
      fi
      ;;
  esac
  echo "Checking package backport $patch_name"
  git -C feeds/packages apply --check "$p"
  echo "Applying package backport $patch_name"
  git -C feeds/packages apply "$p"
done

PACKAGES_PATCHSET_SHA="$(find "$ROOT/patches/packages" -maxdepth 1 -type f -name '*.patch' -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1)"
printf 'PACKAGES_PATCHSET_SHA=%s\n' "$PACKAGES_PATCHSET_SHA" >> "$ROOT/build-info.env"


./scripts/feeds install -a
echo "::endgroup::"

if [ -d "$ROOT/files" ]; then
  echo "::group::Copy rootfs overlays (collision-safe)"
  copy_overlay_tree "$ROOT/files" files "files"
  echo "::endgroup::"
fi

echo "::group::Config"
if [ ! -f "$ROOT/config/base.diffconfig" ]; then
  echo "::error::config/base.diffconfig not found - commit it to the repo (see README)"
  exit 1
fi
: > .config
cat "$ROOT/config/base.diffconfig" >> .config

# extra-packages.txt: one package per line, "#" comments allowed.
# A leading "-" removes a package (e.g. "-ppp").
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

cat >> .config <<'EOF'
CONFIG_DEVEL=y
CONFIG_CCACHE=y
CONFIG_VERSION_DIST="OpenWrt (unofficial)"
EOF

make defconfig

# These settings must survive Kconfig resolution; otherwise an empty cache
# directory could be saved while OpenWrt silently compiles without ccache.
for symbol in CONFIG_DEVEL CONFIG_CCACHE; do
  grep -Fxq "${symbol}=y" .config || {
    echo "::error::${symbol} was dropped by make defconfig; refusing an uncached build"
    exit 1
  }
done

echo "::group::Inspect the exact mac80211 backports source for PR #24658"
make package/kernel/mac80211/download -j1 V=s
"$ROOT/scripts/check-backports-ath11k-uaf.sh"
echo "::endgroup::"

if [ -n "${EXPECTED_DEVICES:-}" ]; then
  n=$(grep -cE "^CONFIG_TARGET_DEVICE_${TARGET}_${SUBTARGET}_DEVICE_.*=y" .config || true)
  if [ "$n" -ne "$EXPECTED_DEVICES" ]; then
    echo "::error::Expected $EXPECTED_DEVICES device profiles enabled, found $n"
    exit 1
  fi
fi
python3 "$ROOT/scripts/verify-ipq-wifi-bdf.py"
echo "::endgroup::"