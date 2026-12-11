# CAKE backlog-overflow integration audit — 2026-12-11

## Decision

Do **not** stage the current upstream backlog-overflow series into the JIDU6611 firmware yet. The newest posting found is Jamal Hadi Salim's net-next v17 0/4, posted 2026-12-10. Its final CAKE split-admission reservation still has an unresolved review question. Wait for the next revision or explicit resolution, then rebase the complete series together with this branch's CAKE-MQ and standard split-GSO patch stack.

This is a safety gate, not a rejection of the fix. The series addresses a real 32-bit qdisc backlog-accounting wrap and contains important generic-qdisc fixes. It is not a CAKE throughput/latency optimization.

## Current branch baseline

The selected profile remains `CAKE_MQ_STAGE=cake-707`. The staged CAKE series is:

- 701-04 and 701-05
- 707, 708 and 709
- 728-01 and 728-02
- 730-01, 730-02 and 730-04

The disputed 730-03 whole-short-GSO-aggregate optimization and its local runtime switch 731 have been removed. The baseline uses normal CAKE split-GSO handling.

Do not change the current QoSmate runtime baseline as part of this work:
- Download: 495000 kbit/s
- Upload: 390000 kbit/s
- DiffServ4
- CAKE-MQ enabled
- Autorate ingress disabled
- Software and hardware flow offload disabled

## Upstream backlog-overflow series v17

Cover letter: https://lists.openwall.net/netdev/2026/12/10/

Base commit stated by the posting: `83b32e3aedf0b12c2f07f35819d3c227132c17a5` (net-next, not the JIDU OpenWrt Linux 6.18.66 build base).

The four patches are:
1. CAKE classifier refactor: return the classifier result to the caller.
2. Give CAKE's split-GSO path a dedicated list iterator.
3. Add shared qdisc backlog-overflow protection, saturating/remodularizing shared accounting and adding ancestor-room checks across multiple qdiscs.
4. Separate CAKE key extraction from flow resolution, move GSO split/admission before flow resolution, and refuse a split that an ancestor cannot account for.

The cover letter describes a 34-file change (809 insertions / 127 deletions), explicitly for net-next and without a stable backport request. It is not safe to cherry-pick only patch 3/4 or 4/4: patch 4 depends on the classifier and split-list refactors, and the generic ancestor accounting must remain consistent with the other qdiscs.

### Open review blocker

In the v17 4/4 discussion on 2026-12-10, Toke questioned why the split reserves:

`2 * max(segment_sum, original_len)`

Jamal explained the intended duplicate-parent case, then acknowledged the qdisc lock may make that extra reservation unnecessary and said he would test further / might send v18. This is not a cosmetic question: it changes the ancestor room check and can lead to unnecessary packet drops under a full backlog. Do not freeze v17 into this firmware until this is resolved in a newer revision or with an upstream-confirmed rationale.

## Interaction with the current CAKE baseline

The branch no longer carries 730-03 or its local runtime switch 731. There is no retained-whole-GSO-aggregate dequeue/reclaim lifecycle to merge against, and the baseline keeps normal CAKE split-GSO handling.

The v17 series still changes CAKE classification, GSO split-list handling and split admission, and it also changes shared qdisc/ancestor accounting. It must therefore be reconciled with the actual 6.18.66 source and retained patches 701-04/05, 707/708/709, 728-01/02 and 730-01/02/04. Removing 730-03 reduces semantic overlap; it does not make a partial cherry-pick safe or eliminate the need for full qdisc and ancestor-accounting tests.

## Separate CAKE hardening series (merged to net-next 2026-10-21)

A different four-patch CAKE series was merged to net-next on 2026-10-21:
- serialize netlink reconfiguration with the datapath;
- propagate tin-purge backlog reductions to classful parents;
- widen CAKE memory-accounting counters to u64 and clamp the u32 stats export;
- remove an unreachable netlink dump error check.

This is correctness/hardening, not a gaming-latency optimization. In the current profile, autorate is disabled, CAKE is used as a root shaper rather than a CAKE leaf under HTB, and the memory-wrap case requires an extreme memory-accounting range. It can be evaluated as a separate 6.18 backport later, but it should not be mixed into the GSO/backlog rework without checking the exact target source and tests.

## Required gates before integration

1. Recheck netdev for v18 or a maintainer-confirmed resolution of the v17 reservation question.
2. Rebase the complete finalized series onto the exact OpenWrt 6.18.66 source plus PR #26498, PR #27039 and this branch's current kernel patch stack.
3. Reconcile all CAKE hunks against the retained 701-04/701-05/707-709/728/730-01/02/04 stack; 730-03 and 731 are absent. Keep the selected `cake-707` profile and all unrelated JIDU board/Wi-Fi files unchanged.
4. Run source preflight, generic/kernel patch application, CAKE-MQ and CAKE tc tests, then the complete six-device firmware build.
5. On the JIDU6611, compare the unchanged baseline with the candidate under idle, saturated download, saturated upload and Moonlight/Quest 3 streaming. Record loaded RTT p50/p95/p99, jitter, loss, qdisc backlog/drops, CPU/softirq and streaming frame latency. Keep the candidate only if it does not worsen tail latency or introduce drops/stalls.

Until those gates pass, the production CAKE profile remains unchanged. No 730-03 or 731 runtime behavior is part of this branch baseline.

## 2026-12-11 follow-up: 730-03 review resolution

The per-packet-cost series that introduced the short-GSO whole-aggregate change received an explicit maintainer objection on 2026-12-07. Toke Høiland-Jørgensen asked that the patch be dropped from the series, describing the implementation as too complex for a marginal performance optimization:

https://lists.openwall.net/netdev/2026/12/07/725

The patch's published IPQ8074 measurements compare cycles per received packet and p99.9 delay from one run per test image. They do not show a repeatable benefit to Moonlight/Quest 3 frame pacing, and they do not resolve the complexity concern. Accordingly, the next integration must not assume 730-03 is accepted upstream.

For this JIDU6611 branch, the current `cake-707` profile is retained as the comparison baseline; it is not silently changed here. Before a revised CAKE candidate is built, explicitly compare the current profile with a profile that omits 730-03, then decide whether a simpler implementation can preserve benefit without the disputed dequeue-time aggregate replacement.

The backlog-overflow v17 series must be reconciled against whichever 730-03 decision is made. Do not force its 4/4 CAKE admission/flow-resolution changes over the current patch. No v17 backlog-overflow patch is staged by this follow-up.
