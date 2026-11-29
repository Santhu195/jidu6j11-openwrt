#!/usr/bin/env bash
# Verify that Linux 6.18.65 keeps VLAN priority bits out of flowtable tuple IDs.
set -euo pipefail

src="${1:?usage: verify-netfilter-flowtable-vlan.sh nf_flow_table_ip.c}"
if [ ! -s "$src" ]; then
  echo "::error::Prepared netfilter flowtable source is missing or empty: $src"
  exit 1
fi

if ! grep -Fq 'tuple->encap[i].id = skb_vlan_tag_get_id(skb);' "$src"; then
  echo "::error::Hardware-accelerated VLAN tags are not reduced to the 12-bit VID"
  exit 1
fi

if ! grep -Fq 'tuple->encap[i].id = ntohs(veth->h_vlan_TCI) & VLAN_VID_MASK;' "$src"; then
  echo "::error::In-header VLAN tags are not reduced to the 12-bit VID"
  exit 1
fi

echo "::notice::Flowtable VLAN tuple keys use VID only; PCP/DEI bits are excluded"
