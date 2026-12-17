#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail() { echo "::error::$*"; exit 1; }
step() { echo "::group::$*"; }
endstep() { echo "::endgroup::"; }

[[ "${ATH11K_COMPILE_ONLY:-false}" == "true" ]] || fail "ATH11K_COMPILE_ONLY must be true to run this script"
  step "Compile QCN9074 ath11k modules only (no firmware image)"
  cd "$ROOT/openwrt"
  for module_pkg in kmod-ath11k kmod-ath11k-pci kmod-ath11k-ahb; do
    grep -Eq "^CONFIG_PACKAGE_${module_pkg}=(m|y)$" .config || fail "cannot compile unselected ath11k module package: ${module_pkg}"
  done
  # The package compile target traverses host-package and target-toolchain
  # dependencies. Bootstrap them explicitly before asking OpenWrt to compile
  # mac80211, otherwise the clean runner can miss host tools such as
  # libdeflate-gzip even though source preparation succeeded.
  requested_compile_jobs="${ATH11K_COMPILE_JOBS:-0}"
[[ "$requested_compile_jobs" =~ ^[0-9]+$ ]] || fail "ATH11K_COMPILE_JOBS must be 0 (automatic) or a positive integer"
cpu_compile_jobs="$(nproc)"
available_compile_kb="$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo)"
[[ "$available_compile_kb" =~ ^[0-9]+$ ]] && (( available_compile_kb > 0 )) || fail "Unable to determine available memory for ath11k compilation"
memory_compile_jobs=$((available_compile_kb / (3 * 1024 * 1024)))
(( memory_compile_jobs < 1 )) && memory_compile_jobs=1
if (( requested_compile_jobs == 0 )); then
  compile_jobs="$cpu_compile_jobs"
else
  compile_jobs="$requested_compile_jobs"
fi
(( compile_jobs > cpu_compile_jobs )) && compile_jobs="$cpu_compile_jobs"
(( compile_jobs > memory_compile_jobs )) && compile_jobs="$memory_compile_jobs"
(( compile_jobs < 1 )) && compile_jobs=1
echo "Ath11k compile workers: $compile_jobs (CPU limit: $cpu_compile_jobs; RAM limit: $memory_compile_jobs at 3 GiB/worker)"
  [[ "$compile_jobs" =~ ^[0-9]+$ ]] && (( compile_jobs > 0 )) || fail "Invalid compile worker count: $compile_jobs"
  echo "Ath11k compile workers: $compile_jobs"
  echo "Building OpenWrt host tools required by package-specific compilation"
  make tools/install -j"$compile_jobs" V=s
  [[ -x staging_dir/host/bin/libdeflate-gzip ]] || fail "OpenWrt host tools did not provide staging_dir/host/bin/libdeflate-gzip"
  echo "Building the IPQ95xx target toolchain required by kernel-module compilation"
  make toolchain/install -j"$compile_jobs" V=s

  # KernelPackage build rules depend directly on $(LINUX_DIR)/.config.
  # target/linux/prepare only unpacks and patches sources; target/linux/compile
  # runs Kernel/Configure, writes the kernel .config, and builds kernel modules
  # before the mac80211 backports package is compiled.
  echo "Configuring and compiling the IPQ95xx kernel prerequisites"
  make target/linux/compile -j"$compile_jobs" V=s
  python3 - <<'PY'
from pathlib import Path
import sys

configs = list(Path("build_dir").glob("target-*/linux-*/linux-*/.config"))
if len(configs) != 1 or not configs[0].is_file() or configs[0].stat().st_size == 0:
    sys.exit(f"expected exactly one non-empty prepared Linux kernel .config, found {len(configs)}")
print(f"Kernel configuration prerequisite verified: {configs[0]}")
PY

  echo "Compiling the ath11k/mac80211 backports modules"
  make package/kernel/mac80211/compile -j"$compile_jobs" V=s
  python3 - <<'PY'
from pathlib import Path
import re
import struct
import sys

module_dir = "drivers/net/wireless/ath/ath11k"
expected_modules = ("ath11k.ko", "ath11k_pci.ko", "ath11k_ahb.ko")
vermagic_values = {}

for module in expected_modules:
    matches = list(Path("build_dir").glob(
        f"target-*/linux-*/mac80211-*/backports-*/{module_dir}/{module}"
    ))
    if len(matches) != 1 or not matches[0].is_file():
        sys.exit(f"expected exactly one compiled {module}, found {len(matches)}")

    image = matches[0].read_bytes()
    if len(image) < 64 or image[:4] != b"\x7fELF":
        sys.exit(f"{module} is not a valid ELF object")
    if image[4] != 2 or image[5] != 1:
        sys.exit(f"{module} must be ELF64 little-endian")
    machine = struct.unpack_from("<H", image, 18)[0]
    if machine != 183:
        sys.exit(f"{module} has ELF machine {machine}; expected AArch64 (183)")

    vermagic_match = re.search(rb"vermagic=([^\x00]+)", image)
    if not vermagic_match:
        sys.exit(f"{module} has no embedded kernel vermagic metadata")
    vermagic = vermagic_match.group(1).decode("ascii", errors="replace")
    vermagic_values[module] = vermagic
    print(f"Validated {module}: AArch64 ELF64, {len(image)} bytes, vermagic={vermagic}")

if len(set(vermagic_values.values())) != 1:
    sys.exit("ath11k, ath11k_pci and ath11k_ahb were built with different kernel vermagic values")
print("All three ath11k modules have matching kernel vermagic metadata.")
PY
  endstep
