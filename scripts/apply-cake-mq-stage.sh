#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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

# PR #27039 owns the selected CAKE-MQ patch stack. Verify its inventory;
# never copy local duplicates or replace patches supplied by the PR.
required_patches=(
  "target/linux/generic/backport-6.18/701-04-v7.4-net-sched-sch_cake-use-rcu_dereference_bh-in-the-cak.patch"
  "target/linux/generic/backport-6.18/701-05-v7.5-net-sched-sch_cake-fix-unintended-tin-override-with-.patch"
  "target/linux/generic/hack-6.18/710-net-sched-sch_cake-configure-sync_time-via-debugfs.patch"
  "target/linux/generic/pending-6.18/728-01-net-sched-sch_cake-count-the-arriving-packet-in-the-autorate-window.patch"
  "target/linux/generic/pending-6.18/728-02-net-sched-sch_cake-charge-an-SCTP-GSO-packet-by-its-own-segments.patch"
  "target/linux/generic/pending-6.18/730-00-net-sched-sch_cake-annotate-the-reads-of-the-shared-cake_mq-config.patch"
  "target/linux/generic/pending-6.18/730-01-net-sched-sch_cake-give-the-shaper-timer-slack.patch"
  "target/linux/generic/pending-6.18/730-02-net-sched-sch_cake-dither-the-flow-quantum-from-a-per-tin-generator.patch"
  "target/linux/generic/pending-6.18/730-03-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch"
  "target/linux/generic/pending-6.18/730-04-net-sched-sch_cake-share-the-cake_mq-rate-by-backlog-and-flow-weight.patch"
  "target/linux/generic/pending-6.18/730-05-net-sched-sch_cake-form-the-nat-hash-of-a-plain-IPv4-packet-without-the-dissection.patch"
  "target/linux/generic/pending-6.18/730-06-net-sched-sch_cake-answer-the-dequeue-after-an-enqueue-while-the-shaper-holds-back.patch"
)

for relative_path in "${required_patches[@]}"; do
  if [ ! -s "$OPENWRT/$relative_path" ]; then
    echo "::error::PR #27039 CAKE patch missing or empty: $relative_path"
    exit 1
  fi
  echo "Verified PR-owned CAKE patch: $relative_path"
done

# The earlier whole-short-GSO-aggregate optimisation was dropped upstream.
DROPPED_WHOLE_GSO="$OPENWRT/target/linux/generic/pending-6.18/730-03-net-sched-sch_cake-keep-short-GSO-aggregates-whole.patch"
if [ -e "$DROPPED_WHOLE_GSO" ]; then
  echo "::error::Dropped whole-GSO-aggregate CAKE patch must not be staged"
  exit 1
fi

# The current PR renumbers active-flow dissection skipping to 730-03.
LEGACY_ACTIVE_FLOW="$OPENWRT/target/linux/generic/pending-6.18/730-04-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch"
if [ -e "$LEGACY_ACTIVE_FLOW" ]; then
  echo "::error::Legacy duplicate CAKE active-flow patch 730-04 is present"
  exit 1
fi

# Require the reviewed v3 timer-slack safeguards.
timer_patch="$OPENWRT/target/linux/generic/pending-6.18/730-01-net-sched-sch_cake-give-the-shaper-timer-slack.patch"
grep -Fq "cake_wire_len" "$timer_patch" || {
  echo "::error::PR #27039 730-01 is missing charged wire-length timing"
  exit 1
}
grep -Fq "max_slack" "$timer_patch" || {
  echo "::error::PR #27039 730-01 is missing bounded timer slack"
  exit 1
}
grep -Fq "cparams.target >> 3" "$timer_patch" || {
  echo "::error::PR #27039 730-01 is missing the one-eighth tin-target cap"
  exit 1
}

# Protect the reviewed 730-04 (formerly 707) fixes for non-zero initial weights and bounded scans.
cake_mq_patch="$OPENWRT/target/linux/generic/pending-6.18/730-04-net-sched-sch_cake-share-the-cake_mq-rate-by-backlog-and-flow-weight.patch"
grep -Fq "mq_flow_weight = CAKE_MQ_FLOW_WEIGHT" "$cake_mq_patch" || {
  echo "::error::PR #27039 730-04 is missing non-zero flow-weight initialization"
  exit 1
}
grep -Fq "CAKE_MQ_HOSTS_FLOWS" "$cake_mq_patch" || {
  echo "::error::PR #27039 730-04 is missing the bounded host-scan budget"
  exit 1
}
active_flow_patch="$OPENWRT/target/linux/generic/pending-6.18/730-03-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch"
grep -Fq "cake_flow_active" "$active_flow_patch" || {
  echo "::error::PR #27039 730-03 is not the expected active-flow lookup optimisation"
  exit 1
}

echo "CAKE_MQ_STAGE=$STAGE: PR #27039 owns the complete CAKE patch stack; inventory and safety checks passed."
