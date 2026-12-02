#!/usr/bin/env bash
# Verify the Cortex-A73 timer erratum options in the actual generated Linux
# kernel configuration, not the top-level OpenWrt package/target .config.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OPENWRT="$ROOT/openwrt"
CONFIG_DIR="$OPENWRT/build_dir"

if [ ! -d "$CONFIG_DIR" ]; then
  echo "::error::OpenWrt build_dir is missing; run the firmware build first"
  exit 1
fi

mapfile -d '' -t configs < <(
  find "$CONFIG_DIR" -type f \
    -path '*/linux-qualcommbe_ipq95xx/linux-*/.config' -print0
)

if [ "${#configs[@]}" -eq 0 ]; then
  echo "::error::Could not find the generated qualcommbe/ipq95xx Linux kernel .config"
  exit 1
fi

for config in "${configs[@]}"; do
  echo "Checking kernel config: $config"
  for symbol in CONFIG_ARM64_ERRATUM_858921 CONFIG_ARM_ARCH_TIMER_OOL_WORKAROUND; do
    if ! grep -Fxq "$symbol=y" "$config"; then
      echo "::error::Kernel workaround is not enabled in $config: $symbol"
      exit 1
    fi
  done
  echo "Both Cortex-A73 timer workaround options are enabled."
done
