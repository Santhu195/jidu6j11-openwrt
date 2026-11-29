#!/usr/bin/env bash
# Verify the backported per-port BPDU filter at the API and datapath layers.
set -euo pipefail

root="${1:?usage: verify-bridge-bpdu-filter.sh prepared-linux-source-root}"
require() {
  local file="$1" marker="$2" label="$3"
  if [ ! -s "$root/$file" ] || ! grep -Fq "$marker" "$root/$file"; then
    echo "::error::BPDU filter verification failed: $label ($file)"
    exit 1
  fi
}

require include/linux/if_bridge.h 'BR_BPDU_FILTER_BIT,' "internal bridge flag bit"
require include/uapi/linux/if_link.h 'IFLA_BRPORT_BPDU_FILTER,' "netlink UAPI attribute"
require net/bridge/br_forward.c 'BIT(BR_BPDU_FILTER_BIT)' "BPDU multicast flooding filter"
require net/bridge/br_input.c 'BIT(BR_BPDU_FILTER_BIT)' "BPDU receive filter"
require net/bridge/br_stp_bpdu.c 'BIT(BR_BPDU_FILTER_BIT)' "STP BPDU transmit/receive filter"
require net/bridge/br_sysfs_if.c 'BRPORT_ATTR_FLAG(bpdu_filter, BIT(BR_BPDU_FILTER_BIT))' "bridge-port sysfs attribute"
require net/bridge/br_netlink.c 'BIT(BR_BPDU_FILTER_BIT)' "bridge netlink get/set support"
require net/core/rtnetlink.c 'BIT(BR_BPDU_FILTER_BIT)' "rtnetlink bridge-port flag export"

echo "::notice::Per-port BPDU filter API, sysfs, rtnetlink and datapath hooks verified"
