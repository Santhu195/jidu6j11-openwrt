#!/bin/sh
set -eu
[ "$#" -eq 1 ] || { echo "usage: verify-dhcp-gro.sh udp_offload.c" >&2; exit 2; }
[ -s "$1" ]
grep -Fq 'uh->dest == htons(67) || uh->dest == htons(68)' "$1"
echo "DHCP UDP ports 67/68 are excluded from UDP GRO."
