#!/usr/bin/env bash
set -euo pipefail

TOOL="${1:?usage: verify-jidu-bdf-variants.sh <ath11k-bdencoder> <ipq9574-bdf> <qcn9074-bdf>}"
AHB_BDF="${2:?missing IPQ9574/AHB board-2 file}"
PCI_BDF="${3:?missing QCN9074/PCI board-2 file}"

[ -s "$TOOL" ] || { echo "::error::ath11k-bdencoder is missing: $TOOL"; exit 1; }
[ -s "$AHB_BDF" ] || { echo "::error::JIDU IPQ9574 BDF is missing: $AHB_BDF"; exit 1; }
[ -s "$PCI_BDF" ] || { echo "::error::JIDU QCN9074 BDF is missing: $PCI_BDF"; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

check_bdf() {
  local bus="$1" file="$2" expected_jidu6611_md5="$3" label="$4"
  local report="$tmp/$label.info" count sku

  python3 "$TOOL" --info "$file" > "$report"

  count="$(grep -c '^BoardNames\\[' "$report" || true)"
  if [ "$count" -ne 6 ]; then
    echo "::error::$label BDF must contain exactly six board entries; decoder found $count"
    cat "$report"
    exit 1
  fi

  for sku in 6111 6411 6611 6711 6811 6911; do
    local expected="bus=$bus,qmi-chip-id=0,qmi-board-id=255,variant=JIDU$sku"
    if ! grep -Eq "^BoardNames\\[[0-9]+\\]: '$expected'$" "$report"; then
      echo "::error::$label BDF is missing exact calibration identifier: $expected"
      cat "$report"
      exit 1
    fi
  done

  if grep -Eq "variant=JIDU(6111|6411|6611|6711|6811|6911)m[' ]" "$report"; then
    echo "::error::$label BDF contains an unexpected literal 'm' in a decoded variant name"
    cat "$report"
    exit 1
  fi

  if ! grep -Fq "BoardMD5[2]: $expected_jidu6611_md5" "$report"; then
    echo "::error::$label BDF JIDU6611 payload does not match the independently reported factory payload hash"
    cat "$report"
    exit 1
  fi

  echo "::notice::$label BDF: six exact JIDU variants validated; JIDU6611 stock payload hash matches"
  cat "$report"
}

# The JIDU6611 factory payload hashes were reported from the 0:BDF partition
# and agree with the matching JIDU6611 entries in firmware_qca-wireless PR #193.
check_bdf ahb "$AHB_BDF" ac7e638c1ce72e35d9853cf2eac5d424 IPQ9574
check_bdf pci "$PCI_BDF" 79965a8f921c9c8544dbf6deeb48632f QCN9074
