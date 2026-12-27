#!/usr/bin/env bash
# Clone OpenWrt, merge the device-support PR, apply patches, set up feeds and .config.
# Run from anywhere; works relative to the repo root.
# Env: OPENWRT_REPO, OPENWRT_BRANCH, PR_NUMBER, EXTRA_PRS, TARGET, SUBTARGET, EXPECTED_DEVICES, VARIANT
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OPENWRT_REPO="${OPENWRT_REPO:-https://github.com/openwrt/openwrt.git}"
OPENWRT_BRANCH="${OPENWRT_BRANCH:-main}"
PR_NUMBER="${PR_NUMBER:-}"
EXTRA_PRS="${EXTRA_PRS:-}"
TARGET="${TARGET:-qualcommbe}"
SUBTARGET="${SUBTARGET:-ipq95xx}"
SKUS="${SKUS:-6111 6411 6611 6711 6811 6911}"
VARIANT="${VARIANT:-standard}"
case "$VARIANT" in
  standard|minimal) ;;
  *)
    echo "::error::Unknown VARIANT '$VARIANT' (expected standard or minimal)"
    exit 1
    ;;
esac

git config --global user.name "ci"
git config --global user.email "ci@localhost"
shopt -s nullglob

echo "::group::Clone OpenWrt"
rm -rf openwrt
git clone --branch "$OPENWRT_BRANCH" "$OPENWRT_REPO" openwrt
cd openwrt

# Reuse the expensive host tools and IPQ95xx GCC toolchain between CI runs.
# These directories are cached outside the disposable OpenWrt checkout so
# the clean clone above cannot delete them. OpenWrt's own stamps still decide
# which components need rebuilding after source/config changes.
BUILD_CACHE_ROOT="$ROOT/cache/openwrt-build-cache"
TOOLCHAIN_CACHE_SUFFIX="aarch64_cortex-a53_gcc-15.3.0_musl"
mkdir -p "$BUILD_CACHE_ROOT"
for relative_path in \
  "staging_dir/host" \
  "build_dir/host" \
  "staging_dir/toolchain-$TOOLCHAIN_CACHE_SUFFIX" \
  "build_dir/toolchain-$TOOLCHAIN_CACHE_SUFFIX"; do
  cached_path="$BUILD_CACHE_ROOT/$relative_path"
  checkout_path="$ROOT/openwrt/$relative_path"
  mkdir -p "$cached_path" "$(dirname "$checkout_path")"
  if [[ -e "$checkout_path" || -L "$checkout_path" ]]; then
    rm -rf "$checkout_path"
  fi
  ln -s "$cached_path" "$checkout_path"
done
echo "Attached persistent OpenWrt host/toolchain cache (GCC 15.3.0, IPQ95xx)."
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
    if [ "$n" != "27039" ] && [ "$n" != "27480" ]; then
      echo "::error::Extra OpenWrt PR #$n has merge conflicts; no automatic resolution is defined"
      exit 1
    fi

    if [ "$n" = "27480" ]; then
      mapfile -t conflicts < <(git diff --name-only --diff-filter=U)
      if [ "${#conflicts[@]}" -eq 0 ]; then
        echo "::error::PR #27480 merge failed without identifiable conflict files"
        exit 1
      fi
      for path in "${conflicts[@]}"; do
        if [ "$path" != "package/kernel/mac80211/Makefile" ]; then
          echo "::error::Unexpected PR #27480 merge conflict: $path"
          exit 1
        fi
        python3 - "$path" <<'PY'
import re, sys
p = sys.argv[1]
text = open(p, encoding="utf-8").read()
pattern = re.compile(r"<<<<<<< [^\n]*\n(.*?)\n=======\n(.*?)\n>>>>>>> [^\n]*\n", re.S)
matches = list(pattern.finditer(text))
if len(matches) != 1:
    sys.exit(f"expected exactly 1 PKG_RELEASE conflict in {p}, found {len(matches)}")
ours, theirs = matches[0].group(1), matches[0].group(2)
m_ours = re.fullmatch(r"PKG_RELEASE:=(\d+)", ours.strip())
m_theirs = re.fullmatch(r"PKG_RELEASE:=(\d+)", theirs.strip())
if not (m_ours and m_theirs):
    sys.exit(f"conflict in {p} is not a pure PKG_RELEASE bump; refusing automatic resolution")
resolved_rel = max(int(m_ours.group(1)), int(m_theirs.group(1)))
resolved = text[:matches[0].start()] + f"PKG_RELEASE:={resolved_rel}\n" + text[matches[0].end():]
open(p, "w", encoding="utf-8", newline="\n").write(resolved)
print(f"Resolved single PKG_RELEASE conflict in {p} (kept {resolved_rel} over {min(int(m_ours.group(1)), int(m_theirs.group(1)))}).")
PY
        git add -- "$path"
      done
      if [ -n "$(git diff --name-only --diff-filter=U)" ]; then
        echo "::error::Unresolved merge conflicts remain after PR #27480 PKG_RELEASE resolution"
        exit 1
      fi
      git commit --no-edit
      EXTRA_PR_SHAS="$EXTRA_PR_SHAS $n:$sha"
      continue
    fi

    # PR #27039's branch is based on an older OpenWrt main revision. These
    # three conflicting files were independently updated on current main, so
    # comparing HEAD directly with the PR head misclassifies upstream changes.
    # Compare the PR head with its actual merge-base instead; only hunk-offset
    # refreshes are eligible for automatic resolution.
    pr_merge_base="$(git merge-base HEAD "$sha")" || {
      echo "::error::Cannot determine PR #27039 merge-base"
      exit 1
    }
    if [ -z "$pr_merge_base" ]; then
      echo "::error::PR #27039 merge-base is empty"
      exit 1
    fi
    echo "Validating PR #27039 conflict files against merge-base $pr_merge_base"

    mapfile -t conflicts < <(git diff --name-only --diff-filter=U)
    if [ "$(git diff --name-only --diff-filter=U | wc -l)" -eq 0 ]; then
      echo "::error::PR #27039 merge failed without identifiable conflict files"
      exit 1
    fi

    for path in "${conflicts[@]}"; do
      if [ "$path" = "target/linux/generic/hack-6.18/650-netfilter-add-xt_FLOWOFFLOAD-target.patch" ]; then
        python3 - "$path" <<'PY'
import re, sys
p = sys.argv[1]
text = open(p, encoding="utf-8").read()
pattern = re.compile(r"<<<<<<< [^\n]*\n(.*?)\n=======\n(.*?)\n>>>>>>> [^\n]*\n", re.S)
matches = list(pattern.finditer(text))
if len(matches) != 1:
    sys.exit(f"expected exactly 1 hunk-offset conflict in {p}, found {len(matches)}")
ours, theirs = matches[0].group(1), matches[0].group(2)
norm = lambda s: re.sub(r"^@@ -\d+(?:,\d+)? \+\d+(?:,\d+)? @@", "@@ HUNK_OFFSETS_NORMALIZED @@", s, flags=re.M)
if norm(ours) != norm(theirs):
    sys.exit(f"conflict in {p} changes more than hunk offsets; refusing automatic resolution")
resolved = text[:matches[0].start()] + ours + "\n" + text[matches[0].end():]
open(p, "w", encoding="utf-8", newline="\n").write(resolved)
print(f"Resolved single hunk-offset conflict in {p} (kept main offset and PR #27039 changes).")
PY
        git add -- "$path"
        continue
      fi

      case "$path" in
        target/linux/ath79/patches-6.18/900-unaligned_access_hacks.patch|target/linux/generic/hack-6.18/721-net-add-packet-mangeling.patch|target/linux/ipq40xx/patches-6.18/701-net-dsa-add-out-of-band-tagging-protocol.patch)
          ;;
        *)
          echo "::error::Unexpected PR #27039 merge conflict: $path"
          exit 1
          ;;
      esac

      if ! diff -u \
        <(git show "$pr_merge_base:$path" | sed -E 's/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/@@ HUNK_OFFSETS_NORMALIZED @@/') \
        <(git show "$sha:$path" | sed -E 's/^@@ -[0-9]+(,[0-9]+)? \+[0-9]+(,[0-9]+)? @@/@@ HUNK_OFFSETS_NORMALIZED @@/') \
        >/dev/null; then
        echo "::error::PR #27039 changes more than hunk offsets relative to merge-base in $path; refusing automatic resolution"
        exit 1
      fi

      echo "Keeping current OpenWrt main version after confirming PR #27039 only refreshed hunk offsets: $path"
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
VARIANT=$VARIANT
EOF
echo "::endgroup::"

echo "::group::Apply patches/openwrt"
for p in "$ROOT"/patches/openwrt/*.patch; do
  echo "Applying $p"
  git am --3way "$p"
done
echo "::endgroup::"

# PR #27480 sets mac80211 PKG_RELEASE to 23. This branch adds the ath11k
# TX/AQL series and mac80211 airtime prerequisites, so rebuild this package
# after upstream PRs are applied.
mac80211_makefile="package/kernel/mac80211/Makefile"
if [[ ! -f "$mac80211_makefile" ]]; then
  echo "::error::mac80211 Makefile is missing after upstream PR merges"
  exit 1
fi
mac80211_release_count="$(grep -c '^PKG_RELEASE:=' "$mac80211_makefile" || true)"
mac80211_release="$(sed -n 's/^PKG_RELEASE:=//p' "$mac80211_makefile")"
if [[ "$mac80211_release_count" != "1" || ( "$mac80211_release" != "23" && "$mac80211_release" != "24" && "$mac80211_release" != "25" ) ]]; then
  echo "::error::Expected exactly one mac80211 PKG_RELEASE:=23, 24, or 25 after PR #27480; found count=$mac80211_release_count value=$mac80211_release"
  exit 1
fi
sed -i -E 's/^PKG_RELEASE:=(23|24|25)$/PKG_RELEASE:=26/' "$mac80211_makefile"
[[ "$(grep -c '^PKG_RELEASE:=' "$mac80211_makefile")" == "1" ]] || {
  echo "::error::mac80211 release field became ambiguous after bump"
  exit 1
}
grep -Fxq 'PKG_RELEASE:=26' "$mac80211_makefile" || {
  echo "::error::Guarded mac80211 release bump ${mac80211_release} -> 26 failed"
  exit 1
}
echo "Guarded mac80211 release bump applied: ${mac80211_release} -> 26"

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

      # OpenWrt PR #27480 already installs Sahil's original 958 patch. This
      # router branch carries a narrowly rebased copy because local patch 983
      # replaces the RX IDR with a bounded table. Replace only the exact
      # upstream PR blob; any other upstream version/collision remains fatal.
      if [[ "$label" == "ath11k" &&
            "$relative_path" == "958-wifi-ath11k-allocate-rxdma-monitor-buffers-lazily.patch" &&
            -f "$destination_file" && ! -L "$destination_file" ]]; then
        upstream_sha="$(git -C "$ROOT/openwrt" hash-object "$destination_file")"
        if [[ "$upstream_sha" != "881d1a4a5c78c165d3ee1d699a0671364a64fd6e" ]]; then
          echo "::error::Refusing to replace unexpected upstream PR #27480 ath11k 958 patch (blob $upstream_sha)"
          return 1
        fi
        cp -p "$source_file" "$destination_file"
        echo "Rebased exact upstream PR #27480 ath11k 958 patch for local RX-buffer-table patch 983"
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

# bdf/ contains both original multi-variant source containers and the twelve
# reviewed per-SKU board files. Copy them byte-for-byte; never synthesize a
# per-SKU file by renaming the multi-variant source.
echo "::endgroup::"

echo "::group::Copy kernel/device overlays (collision-safe)"
copy_overlay_tree "$ROOT/tree" . "tree"
echo "::endgroup::"

# Fail on Qualcomm kernel patch-series collisions immediately after overlays are staged,
# before feed installation and Kconfig generation. This prevents expensive preflight work
# when an upstream refresh reuses a local numeric patch prefix.
echo "::group::Validate resolved Qualcomm kernel patch numbering (early)"
python3 - <<'PY'
from pathlib import Path
import re
import sys

directory = Path("target/linux/qualcommbe/patches-6.18")
if not directory.is_dir():
    sys.exit(f"Qualcomm kernel patch directory missing: {directory}")
seen = {}
for patch in sorted(directory.glob("*.patch")):
    match = re.match(r"^(\d{4})-", patch.name)
    if not match:
        continue
    prefix = match.group(1)
    previous = seen.get(prefix)
    if previous:
        sys.exit(
            f"Qualcomm kernel patch-series collision before config generation: "
            f"{prefix}: {previous} and {patch.name}; renumber the local patch "
            "after checking upstream ordering"
        )
    seen[prefix] = patch.name
print(f"Qualcomm kernel patch numbering OK: {len(seen)} unique numeric prefixes.")
PY
echo "::endgroup::"

# Linux stable v6.18.68 already contains both TCP fraglist fixes:
# 654-01 (TCP head COW) and 654-02 (shared TCP/UDP fraglist eligibility).
# PR #27039 carries the original 6.18 backports; omit both only when the
# active 6.18 stable sublevel already includes them.
kernel_details="target/linux/generic/kernel-6.18"
[[ -s "$kernel_details" ]] || {
  echo "::error::Kernel version details file is missing: $kernel_details"
  exit 1
}
kernel_sublevel="$(sed -nE 's/^LINUX_VERSION-6\.18[[:space:]]*=[[:space:]]*\.([0-9]+)[[:space:]]*$/\1/p' "$kernel_details" | head -n1)"
if [[ ! "$kernel_sublevel" =~ ^[0-9]+$ ]]; then
  echo "::error::Cannot determine Linux 6.18 stable sublevel from $kernel_details"
  exit 1
fi
if (( kernel_sublevel >= 68 )); then
  tcp_gso_backports=(
    "target/linux/generic/backport-6.18/654-01-v7.4-net-gso-cow-head-on-tcp-fraglist-fallback-to-skb_segment.patch|Subject: [PATCH] net: gso: cow head on tcp fraglist fallback to skb_segment|skb_cow_head(skb, 0)"
    "target/linux/generic/backport-6.18/654-02-v7.4-net-gso-fall-back-to-skb_segment-when-fraglist-cannot-satisfy-checksum.patch|Subject: [PATCH] net: gso: fall back to skb_segment when fraglist cannot|can_checksum_protocol(features, proto)"
  )
  for entry in "${tcp_gso_backports[@]}"; do
    IFS='|' read -r patch expected_subject expected_symbol <<< "$entry"
    [[ -f "$patch" ]] || continue
    grep -Fq "$expected_subject" "$patch" || {
      echo "::error::Refusing to remove an unexpected TCP GSO backport: $patch"
      exit 1
    }
    grep -Fq "$expected_symbol" "$patch" || {
      echo "::error::TCP GSO backport lacks its expected implementation: $patch"
      exit 1
    }
    rm -- "$patch"
    echo "Skipped duplicate upstream TCP GSO backport on Linux 6.18.$kernel_sublevel: $(basename "$patch")"
  done
else
  echo "Keeping TCP GSO backports 654-01/654-02 for Linux 6.18.$kernel_sublevel."
fi

# Apply the single CAKE_MQ profile selected for this JIDU6611 integration image.
bash "$ROOT/scripts/apply-cake-mq-stage.sh"

echo "::group::Copy ath11k patches (collision-safe)"
copy_overlay_tree "$ROOT/patches/ath11k" package/kernel/mac80211/patches/ath11k "ath11k"
echo "::endgroup::"

echo "::group::Copy mac80211 AQL subsystem patches (collision-safe)"
copy_overlay_tree "$ROOT/patches/subsys" package/kernel/mac80211/patches/subsys "mac80211-subsys"
echo "::endgroup::"


echo "::group::Verify merged iwinfo IPQ9574 device ID"
# iwinfo PR #51 is merged upstream; verify the exact source revision selected by OpenWrt.
iwinfo_makefile="package/network/utils/iwinfo/Makefile"
if [ ! -f "$iwinfo_makefile" ]; then
  echo "::error::Cannot verify merged iwinfo device ID: $iwinfo_makefile is missing"
  exit 1
fi
iwinfo_source_version="$(sed -n 's/^PKG_SOURCE_VERSION:=//p' "$iwinfo_makefile" | head -n1)"
if [[ ! "$iwinfo_source_version" =~ ^[0-9a-f]{40}$ ]]; then
  echo "::error::Cannot verify merged iwinfo device ID: invalid upstream PKG_SOURCE_VERSION"
  exit 1
fi
iwinfo_devices="$(mktemp)"
if ! curl -fsSL --retry 3 "https://raw.githubusercontent.com/openwrt/iwinfo/$iwinfo_source_version/devices.txt" -o "$iwinfo_devices"; then
  rm -f "$iwinfo_devices"
  echo "::error::Cannot inspect pinned iwinfo source $iwinfo_source_version"
  exit 1
fi
if ! grep -Fq '"qcom,ipq9574-wifi"' "$iwinfo_devices"; then
  rm -f "$iwinfo_devices"
  echo "::error::Merged iwinfo PR #51 device ID is missing from pinned source $iwinfo_source_version"
  exit 1
fi
rm -f "$iwinfo_devices"
printf 'IWINFO_SOURCE_VERSION=%s\n' "$iwinfo_source_version" >> "$ROOT/build-info.env"
printf 'IWINFO_IPQ9574_DEVICE_ID_SOURCE=upstream\n' >> "$ROOT/build-info.env"
echo "Merged iwinfo IPQ9574 device ID verified in $iwinfo_source_version"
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
echo "max_size = 5.0G" > "$ROOT/cache/ccache/ccache.conf"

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
    0001-tailscale-bump-1.106.8.patch)
      tailscale_makefile="feeds/packages/net/tailscale/Makefile"
      if grep -Fxq 'PKG_VERSION:=1.106.8' "$tailscale_makefile"; then
        echo "Tailscale 1.106.8 already present in feed; skip duplicate bump patch"
        continue
      fi
      if ! grep -Fxq 'PKG_VERSION:=1.106.5' "$tailscale_makefile"; then
        echo "::error::Unexpected Tailscale feed version; review 0001-tailscale-bump-1.106.8.patch"
        exit 1
      fi
      ;;
    0002-tailscale-upgrade-cleanup.patch)
      tailscale_makefile="feeds/packages/net/tailscale/Makefile"
      tailscale_init="feeds/packages/net/tailscale/files/tailscale.init"
      if grep -Fxq 'PKG_VERSION:=1.106.8' "$tailscale_makefile" &&
         grep -Fxq 'PKG_RELEASE:=2' "$tailscale_makefile" &&
         grep -Fq 'service_running || /usr/sbin/tailscaled --cleanup' "$tailscale_init" &&
         grep -Fq 'procd_set_param file /usr/sbin/tailscaled' "$tailscale_init" &&
         grep -Fq 'service_stopped()' "$tailscale_init"; then
        echo "Tailscale 1.106.8 upgrade fix already present; skip duplicate patch"
        continue
      fi
      if ! grep -Fxq 'PKG_VERSION:=1.106.8' "$tailscale_makefile" ||
         ! grep -Fxq 'PKG_RELEASE:=1' "$tailscale_makefile"; then
        echo "::error::Unexpected Tailscale feed version/release; review the upgrade patch"
        exit 1
      fi
      ;;
    0004-miniupnpd-bump-2.3.14.patch)
      miniupnpd_makefile="feeds/packages/net/miniupnpd/Makefile"
      if grep -Fxq 'PKG_VERSION:=2.3.14' "$miniupnpd_makefile"; then
        echo "miniupnpd 2.3.14 already present in feed; skip duplicate bump patch"
        continue
      fi
      if ! grep -Fxq 'PKG_VERSION:=2.3.11' "$miniupnpd_makefile"; then
        echo "::error::Unexpected miniupnpd feed version; review 0004-miniupnpd-bump-2.3.14.patch"
        exit 1
      fi
      ;;
    0005-fping-bump-5.6.patch)
      fping_makefile="feeds/packages/net/fping/Makefile"
      if grep -Fxq 'PKG_VERSION:=5.6' "$fping_makefile"; then
        echo "fping 5.6 already present in feed; skip duplicate bump patch"
        continue
      fi
      if ! grep -Fxq 'PKG_VERSION:=5.3' "$fping_makefile"; then
        echo "::error::Unexpected fping feed version; review 0005-fping-bump-5.6.patch"
        exit 1
      fi
      ;;
    0006-mtr-bump-0.97.patch)
      mtr_makefile="feeds/packages/net/mtr/Makefile"
      if grep -Fxq 'PKG_VERSION:=0.97' "$mtr_makefile"; then
        echo "mtr 0.97 already present in feed; skip duplicate bump patch"
        continue
      fi
      if ! grep -Fxq 'PKG_VERSION:=0.95' "$mtr_makefile"; then
        echo "::error::Unexpected mtr feed version; review 0006-mtr-bump-0.97.patch"
        exit 1
      fi
      ;;
    0003-tailscale-go-memory-controls.patch)
      tailscale_init="feeds/packages/net/tailscale/files/tailscale.init"
      if grep -Fq 'GOMEMLIMIT="$gomemlimit"' "$tailscale_init"; then
        echo "Tailscale Go memory controls already present; skip duplicate patch"
        continue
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

if [ -n "${KMODS_URL:-}" ]; then
  mkdir -p files/etc/apk/repositories.d
  echo "$KMODS_URL" > files/etc/apk/repositories.d/kmods.list
fi

echo "::group::Config"
if [ ! -f "$ROOT/config/base.diffconfig" ]; then
  echo "::error::config/base.diffconfig not found - commit it to the repo (see README)"
  exit 1
fi
: > .config
cat "$ROOT/config/base.diffconfig" >> .config

# extra-packages.txt: one package per line, "#" comments allowed.
# The minimal profile intentionally omits this optional package layer only.
case "$VARIANT" in
  standard)
    if [ ! -f "$ROOT/config/extra-packages.txt" ]; then
      echo "::error::config/extra-packages.txt is required for VARIANT=standard"
      exit 1
    fi
    awk '
      /^[[:space:]]*(#|$)/ { next }
      {
        p = $1
        if (substr(p, 1, 1) == "-") print "# CONFIG_PACKAGE_" substr(p, 2) " is not set"
        else                        print "CONFIG_PACKAGE_" p "=y"
      }
    ' "$ROOT/config/extra-packages.txt" >> .config
    ;;
  minimal)
    echo "VARIANT=minimal: skipping config/extra-packages.txt; all source, kernel, Wi-Fi, BDF and rootfs overlays remain enabled."
    ;;
esac

cat >> .config <<'EOF'
CONFIG_DEVEL=y
CONFIG_CCACHE=y
CONFIG_VERSION_DIST="OpenWrt (unofficial)"
EOF

if [[ "${ALL_KMODS:-false}" == "true" ]]; then
  echo "CONFIG_ALL_KMODS=y" >> .config
  echo "ALL_KMODS=true: building all kernel module packages."
else
  echo "ALL_KMODS=false: building only kernel modules selected by the firmware profile."
fi

# OpenWrt exposes the GDB setting only when TOOLCHAINOPTS is enabled.
# Otherwise GDB is a hidden symbol whose default is y for an in-tree toolchain,
# so defconfig discards a bare "# CONFIG_GDB is not set". Expose the options
# menu for compile-only validation and CI firmware builds, then disable GDB.
if [[ "${ATH11K_COMPILE_ONLY:-false}" == "true" || "${DISABLE_TOOLCHAIN_GDB:-false}" == "true" ]]; then
  echo "CONFIG_TOOLCHAINOPTS=y" >> .config
  echo "# CONFIG_GDB is not set" >> .config
  echo "Compile-only validation: target GDB disabled (not required for modules)."
fi

make defconfig

if [[ "${ATH11K_COMPILE_ONLY:-false}" == "true" || "${DISABLE_TOOLCHAIN_GDB:-false}" == "true" ]]; then
  grep -Fxq 'CONFIG_TOOLCHAINOPTS=y' .config || {
    echo "::error::Compile-only validation did not retain TOOLCHAINOPTS"
    exit 1
  }
  grep -Fxq '# CONFIG_GDB is not set' .config || {
    echo "::error::Compile-only validation unexpectedly enabled target GDB"
    exit 1
  }
fi

# These settings must survive Kconfig resolution; otherwise an empty cache
# directory could be saved while OpenWrt silently compiles without ccache.
for symbol in CONFIG_DEVEL CONFIG_CCACHE; do
  grep -Fxq "${symbol}=y" .config || {
    echo "::error::${symbol} was dropped by make defconfig; refusing an uncached build"
    exit 1
  }
done

grep -Fxq 'CONFIG_TARGET_PER_DEVICE_ROOTFS=y' .config || {
  echo "::error::CONFIG_TARGET_PER_DEVICE_ROOTFS was dropped by make defconfig; refusing a shared multi-profile rootfs"
  exit 1
}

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
