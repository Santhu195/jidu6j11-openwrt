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
require include/linux/if_bridge.h '#define BR_BPDU_FILTER' "internal bridge flag mask"
require include/uapi/linux/if_link.h 'IFLA_BRPORT_BPDU_FILTER,' "netlink UAPI attribute"
require net/bridge/br_forward.c 'BR_BPDU_FILTER' "BPDU multicast flooding filter"
require net/bridge/br_input.c 'BR_BPDU_FILTER' "BPDU receive filter"
require net/bridge/br_stp_bpdu.c 'BR_BPDU_FILTER' "STP BPDU transmit/receive filter"
require net/bridge/br_sysfs_if.c 'brport_attr_bpdu_filter' "bridge-port sysfs attribute"
require net/bridge/br_netlink.c 'IFLA_BRPORT_BPDU_FILTER' "bridge netlink get/set support"

echo "::notice::Per-port BPDU filter API, sysfs and datapath hooks verified"
