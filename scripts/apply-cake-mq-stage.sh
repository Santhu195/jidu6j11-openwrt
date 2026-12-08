#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OPENWRT="$ROOT/openwrt"
STAGE=cake-730-all
if printenv CAKE_MQ_STAGE >/dev/null 2>&1; then
  STAGE="$(printenv CAKE_MQ_STAGE)"
fi

[ -d "$OPENWRT/target/linux/generic" ] || {
  echo "::error::OpenWrt source tree has not been prepared"
  exit 1
}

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

copy_base() {
  # Current PR #27039 order: upstream RCU fix, then cake_mq tin-selection fix.
  copy_patch "701-04-v7.4-net-sched-sch_cake-use-rcu_dereference_bh-in-the-cak.patch" "target/linux/generic/backport-6.18"
  copy_patch "701-05-v7.5-net-sched-sch_cake-fix-unintended-tin-override-with-.patch" "target/linux/generic/backport-6.18"
  copy_patch "728-01-net-sched-sch_cake-count-the-arriving-packet-in-the-autorate-window.patch" "target/linux/generic/pending-6.18"
  copy_patch "728-02-net-sched-sch_cake-charge-an-SCTP-GSO-packet-by-its-own-segments.patch" "target/linux/generic/pending-6.18"
}
copy_benchmark() {
  copy_patch "708-net-sched-sch_cake-form-the-nat-hash-of-a-plain-IPv4-packet-without-the-dissection.patch" "target/linux/generic/hack-6.18"
  copy_patch "709-net-sched-sch_cake-answer-the-dequeue-after-an-enqueue-while-the-shaper-holds-back.patch" "target/linux/generic/hack-6.18"
}

case "$STAGE" in
  build1)
    echo "CAKE_MQ stage build1: no Build 2 patches applied"
    ;;
  cake-base)
    copy_base
    ;;
  cake-benchmark)
    copy_base
    copy_benchmark
    ;;
  cake-730-01)
    copy_base
    copy_benchmark
    copy_patch "730-01-net-sched-sch_cake-give-the-shaper-timer-slack.patch" "target/linux/generic/pending-6.18"
    ;;
  cake-730-02)
    copy_base
    copy_benchmark
    copy_patch "730-02-net-sched-sch_cake-dither-the-flow-quantum-from-a-per-tin-generator.patch" "target/linux/generic/pending-6.18"
    ;;
  cake-730-03)
    copy_base
    copy_benchmark
    copy_patch "730-03-net-sched-sch_cake-keep-short-GSO-aggregates-whole.patch" "target/linux/generic/pending-6.18"
    ;;
  cake-730-04)
    copy_base
    copy_benchmark
    copy_patch "730-04-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch" "target/linux/generic/pending-6.18"
    ;;
  cake-730-all)
    copy_base
    copy_benchmark
    copy_patch "730-01-net-sched-sch_cake-give-the-shaper-timer-slack.patch" "target/linux/generic/pending-6.18"
    copy_patch "730-02-net-sched-sch_cake-dither-the-flow-quantum-from-a-per-tin-generator.patch" "target/linux/generic/pending-6.18"
    copy_patch "730-03-net-sched-sch_cake-keep-short-GSO-aggregates-whole.patch" "target/linux/generic/pending-6.18"
    copy_patch "730-04-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch" "target/linux/generic/pending-6.18"
    ;;
  cake-707)
    # Same CAKE-MQ profile as cake-730-all, plus optional dynamic
    # per-TX-queue rate sharing. Used only for A/B testing.
    copy_base
    copy_benchmark
    copy_patch "707-net-sched-sch_cake-share-the-cake_mq-rate-by-backlog-and-flow-weight.patch" "target/linux/generic/hack-6.18"
    copy_patch "730-01-net-sched-sch_cake-give-the-shaper-timer-slack.patch" "target/linux/generic/pending-6.18"
    copy_patch "730-02-net-sched-sch_cake-dither-the-flow-quantum-from-a-per-tin-generator.patch" "target/linux/generic/pending-6.18"
    copy_patch "730-03-net-sched-sch_cake-keep-short-GSO-aggregates-whole.patch" "target/linux/generic/pending-6.18"
    copy_patch "730-04-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch" "target/linux/generic/pending-6.18"
    ;;
  *)
    echo "::error::Unknown CAKE_MQ_STAGE: $STAGE"
    exit 1
    ;;
esac

echo "CAKE_MQ stage selected: $STAGE"
