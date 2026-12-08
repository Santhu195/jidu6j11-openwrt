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
  git merge --no-edit FETCH_HEAD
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

# Confirm PR #27102 patched the upstream Qualcomm config, without replacing it.
for symbol in CONFIG_ARM64_ERRATUM_858921 CONFIG_ARM_ARCH_TIMER_OOL_WORKAROUND; do
  if ! grep -Fxq "$symbol=y" target/linux/qualcommbe/config-6.18; then
    echo "::error::PR #27102 option missing from target/linux/qualcommbe/config-6.18: $symbol"
    exit 1
  fi
done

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
echo "::endgroup::"

echo "::group::Copy kernel/device overlays (collision-safe)"
copy_overlay_tree "$ROOT/tree" . "tree"
echo "::endgroup::"

# Apply the selected CAKE_MQ stage; the workflow defaults to the combined Build 1 + Build 2 benchmark set.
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
  fi

  if [ "$need_patch" -eq 1 ]; then
    mkdir -p package/network/utils/iwinfo/patches
    echo "Fetching iwinfo PR #$n"
    curl -fsSL --retry 3 "https://github.com/openwrt/iwinfo/pull/$n.patch" \
      -o "package/network/utils/iwinfo/patches/900-iwinfo-pr-$n.patch"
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

# Patches for packages in the main packages feed (feeds/packages is a git clone)
for p in "$ROOT"/patches/packages/*.patch; do
  echo "Applying $p to feeds/packages"
  git -C feeds/packages am --3way "$p"
done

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
CONFIG_CCACHE=y
CONFIG_VERSION_DIST="OpenWrt (unofficial)"
EOF

make defconfig

# The top-level OpenWrt .config contains target/package selections, not Linux
# Kconfig symbols. The exact kernel .config is verified after the kernel build
# has generated it (scripts/verify-kernel-config.sh). Re-check the intended
# Linux fragment here so it cannot silently disappear during source preparation.
for symbol in CONFIG_ARM64_ERRATUM_858921 CONFIG_ARM_ARCH_TIMER_OOL_WORKAROUND; do
  if ! grep -Fxq "$symbol=y" target/linux/qualcommbe/config-6.18; then
    echo "::error::Required Cortex-A73 option missing from target/linux/qualcommbe/config-6.18: $symbol"
    exit 1
  fi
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
echo "::endgroup::"