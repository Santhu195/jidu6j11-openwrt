#!/usr/bin/env bash
# Print release notes (markdown) to stdout.
# Usage: HASH=<build hash> SKUS="6111 ..." scripts/gen-release-notes.sh <out-dir>
set -euo pipefail

OUT="${1:?usage: $0 <out-dir>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
: "${HASH:?HASH is not set}"
: "${SKUS:?SKUS is not set}"

# shellcheck disable=SC1091
source "$ROOT/build-info.env"
VARIANT="${VARIANT:-standard}"
case "$VARIANT" in
  standard)
    variant_label="Standard"
    variant_description="includes config/extra-packages.txt"
    ;;
  minimal)
    variant_label="Minimal"
    variant_description="omits optional extra packages but retains the custom BDF, kernel, ath11k, CAKE and rootfs overlays"
    ;;
  *)
    echo "Unknown firmware package profile in build metadata: $VARIANT" >&2
    exit 1
    ;;
esac

declare -A UART=(
  [6111]="3.3 V" [6411]="3.3 V" [6611]="3.3 V"
  [6711]="1.8 V" [6811]="1.8 V" [6911]="1.8 V"
)

upstream_date="$(git -C "$ROOT/openwrt" log -1 --format=%cs "$UPSTREAM_SHA" 2>/dev/null || echo unknown)"

cat <<EOF
Unofficial OpenWrt snapshot builds for the Jio Router AX6000 (JIDU6J11). Not affiliated with Jio or the OpenWrt project.

> **Check your SKU before flashing.** Images are SKU-specific (wifi calibration and UART voltage differ). Flashing the wrong one can break wifi.

**Firmware profile:** $variant_label — $variant_description.

| SKU | UART | Sysupgrade | Initramfs |
|-----|------|------------|-----------|
EOF

for sku in $SKUS; do
  # Image names use the jidu<sku> form, e.g.
  # openwrt-qualcommbe-ipq95xx-jiorouter_ax6000-jidu6111-squashfs-sysupgrade.bin
  sys_f="$(find "$OUT" -maxdepth 1 -name "*-jidu${sku}-*sysupgrade*" | head -n1)"
  init_f="$(find "$OUT" -maxdepth 1 -name "*-jidu${sku}-*initramfs-uImage*" | head -n1)"
  if [ -n "$sys_f" ]; then
    sys_cell="\`$(basename "$sys_f")\` ($(du -h "$sys_f" | cut -f1))"
  else
    sys_cell="_missing_"
  fi
  if [ -n "$init_f" ]; then
    init_cell="\`$(basename "$init_f")\` ($(du -h "$init_f" | cut -f1))"
  else
    init_cell="_missing_"
  fi
  echo "| $sku | ${UART[$sku]:-?} | $sys_cell | $init_cell |"
done

cat <<EOF

**Base:** openwrt/openwrt \`${UPSTREAM_SHA:0:12}\` ($upstream_date)
EOF

if [ -n "$PR_NUMBER" ]; then
  echo "**Device support PR:** #$PR_NUMBER at \`${PR_SHA:0:12}\`"
fi

cat <<EOF

Verify downloads with \`sha256sums\`.

Build-Hash: $HASH
EOF
