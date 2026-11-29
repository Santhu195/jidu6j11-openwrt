#!/usr/bin/env bash
# Verify the JIDU QoSmate changes applied to the pinned v1.9.0 backend.
set -euo pipefail

source_file="${1:?usage: verify-qosmate-classification.sh path/to/qosmate.sh}"
if [ ! -s "$source_file" ]; then
  echo "::error::QoSmate backend source is missing: $source_file"
  exit 1
fi

require() {
  local marker="$1" description="$2"
  if ! grep -Fq "$marker" "$source_file"; then
    echo "::error::QoSmate classification verification failed: $description"
    exit 1
  fi
}

require 'ct mark set (ct mark & 0xffffff40) | (ip dscp & 0x3f) | 0x80 counter' "IPv4 conntrack mask preservation"
require 'ct mark set (ct mark & 0xffffff40) | (ip6 dscp & 0x3f) | 0x80 counter' "IPv6 conntrack mask preservation"
if grep -Fq 'ct mark set ip dscp or 128 counter' "$source_file" ||
   grep -Fq 'ct mark set ip6 dscp or 128 counter' "$source_file"; then
  echo "::error::Unsafe whole-mark overwrite remains in QoSmate backend"
  exit 1
fi

require 'chain qosmate_router_output {' "router output chain"
require 'type filter hook output priority filter + 10; policy accept;' "router output hook priority"
require 'oifname \$wan meta skuid 853 ip dscp set cs6' "AdGuard IPv4 classification"
require 'oifname \$wan meta skuid 853 ip6 dscp set cs6' "AdGuard IPv6 classification"
require 'oifname \$wan udp dport 123 ip dscp set cs6' "NTP IPv4 classification"
require 'oifname \$wan udp dport 123 ip6 dscp set cs6' "NTP IPv6 classification"

echo "::notice::QoSmate preserves non-QoSmate conntrack bits and classifies AdGuard/NTP output as CS6"
