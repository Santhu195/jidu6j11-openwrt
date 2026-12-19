# CAKE backlog-overflow integration audit — 2026-12-13

## Decision

Do **not** stage the current upstream backlog-overflow series into the JIDU6611 firmware.

As of 2026-12-13, the latest confirmed posting I found is Jamal Hadi Salim's net-next v17 0/4 series, posted 2026-12-10. I did **not** find a v18 cover letter in the 2026-12-13 netdev archive or the current Cake mailing-list topic index. Treat v18 as awaited, not as an already-posted series. The v17 thread still contains a Changes Requested marker from 2026-12-12, and the offload-path concern has not been documented as resolved.

This is a safety gate, not a rejection of the fix. The series addresses a real 32-bit qdisc backlog-accounting wrap and contains important generic-qdisc fixes. It is not a CAKE throughput or gaming-latency optimisation.

References:
- v17 cover letter: https://lists.openwall.net/netdev/2026/12/10/
- v17 discussion: https://lists.bufferbloat.net/cake/CAM0EoMnZC7mywUhSy0f9hNqm-EeJ%2BNwxy-%3DKo7LzwQ-BWQw%3D9A%40mail.gmail.com/
- 2026-12-13 netdev archive: https://lists.openwall.net/netdev/2026/12/13/

## Current JIDU6611 CAKE baseline

OpenWrt PR #27039 owns the CAKE-MQ patch stack used by this branch. Its reviewed head at the time of this audit is `3e2138c3d3ebe50bfae04b850fbf7334e5835a88`. The local `scripts/apply-cake-mq-stage.sh` is an inventory and safety verifier; it must not stage local copies over PR-owned patches.

The PR-owned CAKE stack includes:
- 701-04 and 701-05
- 707, 708, 709 and 710
- 728-01 and 728-02
- 730-01 v3, 730-02 and 730-03 (active-flow dissection skip)

The earlier whole-short-GSO-aggregate optimisation was dropped from the per-packet-cost series. The PR's current 730-03 is the active-flow lookup optimisation. Do not confuse it with the earlier whole-GSO-aggregate patch that also used the 730-03 number in an earlier revision. There is no local runtime switch 731 and no retained-whole-GSO dequeue lifecycle in this baseline.

The local patch files under `experiments/cake-mq/` are historical review snapshots only. They are not copied into the prepared OpenWrt tree and must not override PR-owned versions.

## Upstream backlog-overflow series v17

The series bounds the shared qdisc backlog (`sch->qstats.backlog`) so it cannot wrap modulo 2^32. A qdisc using per-CPU statistics is outside this shared-counter guard.

The four patches are:
1. CAKE classifier refactor: return the classifier result to the caller.
2. Give CAKE's split-GSO path a dedicated list iterator.
3. Add shared qdisc backlog-overflow protection, saturating/remodularising shared accounting and adding ancestor-room checks across multiple qdiscs.
4. Separate CAKE key extraction from flow resolution, move GSO split/admission before flow resolution, and refuse a split that an ancestor cannot account for.

The v17 cover letter describes a 34-file change (809 insertions / 127 deletions), targets net-next, and does not request a stable backport. It is not safe to cherry-pick only patch 3/4 or 4/4: patch 4 depends on the classifier and split-list refactors, and generic ancestor accounting must remain consistent across the other qdiscs.

### Outstanding review blockers

The v17 4/4 discussion questioned the split reservation:

`2 * max(segment_sum, original_len)`

The author investigated the duplicate-parent case and said the qdisc-lock theory appeared supported by traces, but also reported a new Sashiko concern involving the offload path. The author then marked the series Changes Requested (`pw-bot: cr`) on 2026-12-12. Until the follow-up explains and resolves both the reservation and offload-path concerns, do not backport v17.

## Interaction with PR #27039's current CAKE stack

The v17 4/4 changes CAKE key extraction and flow resolution. PR #27039's current 730-03 also changes `cake_hash()` and the active-flow fast path. Any future backlog-overflow revision therefore needs a combined rebase and semantic review against the PR-owned 730-03, not a blind patch application.

The backlog series also changes shared qdisc/ancestor accounting across many files. Reconcile the complete finalised series against the exact Linux 6.18 source plus PR #26498, PR #27039 and the JIDU target patch stack. Removing the whole-GSO-aggregate optimisation reduces one area of overlap; it does not make a partial cherry-pick safe.

## Runtime baseline to preserve during A/B testing

Do not modify the live router as part of backlog-overflow or CAKE patch integration. The validated live comparison baseline supplied for this test is:
- Download: 450000 kbit/s
- Upload: 290000 kbit/s
- CAKE RTT: 65 ms
- `packet_steering=0`
- CPU governor: `performance`
- IRQ 97 affinity: CPU2
- DiffServ4, CAKE-MQ enabled, ingress autorate disabled
- Software and hardware flow offload disabled

The repository's shipped QoSmate defaults (495000/390000 kbit/s) are separate and remain unchanged by this audit. Compare the candidate against the existing live baseline, not by silently changing the router to repository defaults.

## Required gates before integration

1. Track netdev and the Cake list for a new v18 or an explicit maintainer-confirmed resolution of the v17 reservation and offload-path concerns. Do not describe v18 as posted until a dated cover letter is verifiable.
2. Rebase the complete accepted series onto the exact OpenWrt Linux 6.18 source with PR #26498, PR #27039 and the current JIDU target patch stack.
3. Reconcile every CAKE hunk against PR #27039's 701-04/05, 707-710, 728-01/02 and 730-01/02/03. In particular, resolve the overlap between backlog-overflow 4/4 and PR 730-03's active-flow hash shortcut.
4. Run source preflight, generic/kernel patch application, CAKE-MQ and CAKE tc tests, then the complete six-device firmware build.
5. Run the built-package verifier for all six JioRouter BDF APKs before release publication.
6. On the JIDU6611, compare the candidate against the unchanged 450/290, RTT 65 ms live baseline under idle, saturated download, saturated upload and Moonlight/Quest 3 streaming. Record loaded RTT p50/p95/p99, jitter, loss, CAKE backlog/drops, CPU/softirq and streaming frame latency. Preserve packet steering, governor and IRQ affinity. Keep the candidate only if it does not worsen tail latency or introduce drops/stalls.

Until those gates pass, no backlog-overflow patch is staged in the firmware and the production CAKE runtime remains unchanged.

## Update — 2026-12-19 (`netdev` & `cake` list check)

- **Backlog-overflow series (`v17` → `v18` → `v19`):** Both `v18` (2026-12-13) and `v19` (`[PATCH net-next v19 0/4] net/sched: cap the accounted backlog before it can wrap`) have now been posted on `cake@lists.bufferbloat.net`. `v19 4/4` resolves the flow post-admission and tags deferred segments with `QDISC_DROP_OVERLIMIT` so `sock_wfree()` avoids running under the active qdisc lock. Keep it **gated** until accepted upstream (still targets `net-next`, not Linux 6.18, and overlaps PR #27039's `730-03` `cake_hash()` path).
- **CAKE per-packet-cost series (`v4`, `netdev/2026/12/19` #262/#265/#268/#274):**
  - `1/4` (`730-00` shared `cake_mq` config reads): **Changes Requested (`pw-bot: cr`)** by Toke Høiland-Jørgensen — split separate fix and pass enqueue-time booleans like `advance_shaper`.
  - `2/4` (`730-01` timer slack): minor comments (justify `1/8 target` / `100 us` bounds, drop redundant comment).
  - `3/4` (`730-02` per-tin quantum dither): **`Acked-by: Toke Høiland-Jørgensen`**.
  - `4/4` (`730-03` active-flow dissection skip): minor comment cleanup only.
  - Cover-letter `v3` benchmark on IPQ807x AX3600 (320/168 Mbit/s PPPoE, `cake_mq` 4 queues) showed no measurable throughput/CPU/latency change beyond run-to-run noise; `730-00`'s main value is closing the `cake_mq_change()` race.
- **CAKE autorate (`v2 1/2`, #290 / `728-01`):** **`Acked-by: Toke Høiland-Jørgensen`** (fixes `u64` underflow when ACK filter drops a longer SACK-bearing ACK right after window close).
- **`net_sched` fix (`#301`):** `net_sched: do not defer qdisc_dequeue_drop() when root is not running` applied to `netdev/net.git` (`696879db2aba`); track for Linux `6.18.x` stable.
- **OpenWrt PR #27039 ownership:** Local duplicate overlays `tree/.../652`, `654-01`, and `654-02` were removed so PR #27039 `v5` rebases and Linux `6.18.68+` native fraglist fixes do not trigger overlay collisions.
