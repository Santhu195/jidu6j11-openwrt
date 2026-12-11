#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OPENWRT="$ROOT/openwrt"
STAGE="${CAKE_MQ_STAGE:-cake-707}"

[ -d "$OPENWRT/target/linux/generic" ] || {
  echo "::error::OpenWrt source tree has not been prepared"
  exit 1
}
[ "$STAGE" = "cake-707" ] || {
  echo "::error::Unsupported CAKE_MQ stage: $STAGE"
  exit 1
}

# The OpenWrt base branch may already contain this disputed patch. Remove
# only this exact CAKE patch before kernel preparation; similarly numbered
# unrelated patches (including the upstream wireless 731 patch) are retained.
UPSTREAM_730_03="$OPENWRT/target/linux/generic/pending-6.18/730-03-net-sched-sch_cake-keep-short-GSO-aggregates-whole.patch"
if [ -e "$UPSTREAM_730_03" ]; then
  rm -f -- "$UPSTREAM_730_03"
  echo "Removed upstream CAKE 730-03; standard split-GSO behavior retained"
fi
if [ -e "$UPSTREAM_730_03" ]; then
  echo "::error::Failed to remove disputed upstream CAKE 730-03 patch"
  exit 1
fi

copy_patch() {
  source="$ROOT/experiments/cake-mq/$1"
  destination="$OPENWRT/$2/$1"
  if [ ! -s "$source" ]; then
    echo "::error::Missing staged CAKE_MQ patch: $source"
    exit 1
  fi
  mkdir -p "$(dirname "$destination")"
  if [ -e "$destination" ]; then
    if cmp -s "$source" "$destination"; then
      echo "Identical CAKE_MQ patch already present: $destination"
      return 0
    fi
    echo "::error::Refusing to overwrite existing OpenWrt patch: $destination"
    exit 1
  fi
  cp -p "$source" "$destination"
  echo "Staged CAKE_MQ patch: $2/$1"
}


# PR #27039 CAKE order: RCU fix, tin fix, autorate/SCTP fixes.
copy_patch "701-04-v7.4-net-sched-sch_cake-use-rcu_dereference_bh-in-the-cak.patch" "target/linux/generic/backport-6.18"
copy_patch "701-05-v7.5-net-sched-sch_cake-fix-unintended-tin-override-with-.patch" "target/linux/generic/backport-6.18"
copy_patch "728-01-net-sched-sch_cake-count-the-arriving-packet-in-the-autorate-window.patch" "target/linux/generic/pending-6.18"
copy_patch "728-02-net-sched-sch_cake-charge-an-SCTP-GSO-packet-by-its-own-segments.patch" "target/linux/generic/pending-6.18"

# NAT hashing and dequeue response improvements.
copy_patch "708-net-sched-sch_cake-form-the-nat-hash-of-a-plain-IPv4-packet-without-the-dissection.patch" "target/linux/generic/hack-6.18"
copy_patch "709-net-sched-sch_cake-answer-the-dequeue-after-an-enqueue-while-the-shaper-holds-back.patch" "target/linux/generic/hack-6.18"

# Single integrated image: CAKE-MQ 707 rate sharing and independent CAKE
# scheduling/flow-hash improvements. The disputed whole-aggregate GSO
# retention patch 730-03 and its local runtime switch 731 are deliberately
# excluded; standard CAKE split-GSO handling remains in use.
copy_patch "707-net-sched-sch_cake-share-the-cake_mq-rate-by-backlog-and-flow-weight.patch" "target/linux/generic/hack-6.18"
copy_patch "730-01-net-sched-sch_cake-give-the-shaper-timer-slack.patch" "target/linux/generic/pending-6.18"
copy_patch "730-02-net-sched-sch_cake-dither-the-flow-quantum-from-a-per-tin-generator.patch" "target/linux/generic/pending-6.18"
copy_patch "730-04-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch" "target/linux/generic/pending-6.18"

echo "CAKE_MQ stage selected: $STAGE (standard split-GSO behavior; 730-03/731 excluded)"
