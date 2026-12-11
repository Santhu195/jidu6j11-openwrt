# New gaming branch — PR integration audit

Date: 2026-12-11  
Branch: `integrate/new-gaming-changes`  
Base: `integrate/jidu6611-cake-27039`

## Purpose

This branch is a separate JIDU6611 gaming/PCVR development line. It preserves the existing branch's board support, custom BDFs, regulatory patch, 30 dBm configuration, ath11k patches, Qualcomm EDMA safeguards, Tailscale files, AdGuard Home and QoSmate baseline. It does not modify `main` or the source branch.

The selected runtime baseline remains:

- QoSmate with CAKE_MQ, DiffServ4.
- Download 495000 kbit/s; upload 390000 kbit/s.
- Hardware and software flow offload disabled.
- Generic `packet_steering` service disabled.
- QCN9074 DP-ring IRQ affinity provided by ath11k patches `96974/96975`.
- `rc.local` controls `txcmpl_*` only; it does not move CE1-CE3, PPDU-end or DP_EXT_IRQ interrupts.

## Candidate PR disposition

| PR | Finding | Action in this branch |
|---|---|---|
| [openwrt/openwrt#26655](https://github.com/openwrt/openwrt/pull/26655) | Fixes packet steering for Wi-Fi netdevs created after boot and changes RPS policy for ath11k RSS devices. | Adapt the delayed-reapply idea inside the existing `files/etc/hotplug.d/net/30-wifi-rps`. Apply AP RPS immediately and retry once after 3 seconds, when RX queues are ready. Do **not** import the generic `packet_steering` policy or enable that service: this router deliberately disables it and owns RPS/XPS through the local hotplug script. |
| [openwrt/openwrt#24191](https://github.com/openwrt/openwrt/pull/24191) | Qualcomm PPE RX skb ownership fixes. | Already present as `tree/target/linux/qualcommbe/patches-6.18/0366-net-ethernet-qualcomm-ppe-fix-rx-skb-ownership-bugs.patch`. The preflight requires one `0366` patch and rejects the obsolete freed-skb patch naming. Do not duplicate it. |
| [openwrt/openwrt#26253](https://github.com/openwrt/openwrt/pull/26253) | ath11k DP-ring IRQ spreading and related IRQ cleanup. | Already selectively represented by `96974/96975`; retain current ordering and the conservative IRQ policy. |
| [openwrt/openwrt#26161](https://github.com/openwrt/openwrt/pull/26161) | Large ath11k/ath12k recovery, RX, descriptor, DMA and key-state series; draft, 39 files. | Audit individual QCN9074-relevant patches only. Do not import the bundle: it has substantial dependencies and patch-number collisions with this tree (including `957` and `959`, where local patches already have different purposes). |
| [openwrt/openwrt#26075](https://github.com/openwrt/openwrt/pull/26075) | Large ath11k/EDMA/PPE per-packet CPU-cost series; draft, 111 files and about 18,000 additions. | Track upstream revisions; do not port the IPQ807x-oriented bundle wholesale to IPQ9574/QCN9074. Any future extraction must be small, independently applicable and tested against the exact target driver. |
| [openwrt/openwrt#27039](https://github.com/openwrt/openwrt/pull/27039) | Generic GSO, CAKE_MQ, flowtable/IFB, firewall4 and PPP series. | Already fetched dynamically by the build workflow. Do not add duplicate local copies. |

### Why #26655 is adapted, not imported wholesale

The existing router policy explicitly sets `network.globals.packet_steering='0'` and disables `/etc/init.d/packet_steering`. The current local hotplug already assigns `RPS=f` to `phy*-ap*`, leaves wired PPE RX RPS at zero, and applies the per-queue XPS masks to WAN/LAN/IFB. Importing #26655's `packet-steering.uc` RSS change and its service reload would therefore be inactive or conflict with this ownership model.

The local three-second retry addresses the relevant timing problem without changing that policy. It must be verified after a Wi-Fi reload and after AP interface recreation: every `rx-*` queue should end with `rps_cpus=f`; wired PPE RX queues should remain `0`; XPS mappings should remain 1,2,4,8.

## CAKE follow-up: backlog overflow and 730-03

### Existing baseline and scope

The selected profile remains `cake-707`, and the current tree carries the PR #27039 patch set including `730-01` through `730-04`. The baseline must remain reproducible before testing any candidate changes.

The backlog-overflow series is a **correctness hardening change**, not a direct gaming-latency optimization. It protects shared 32-bit qdisc backlog accounting against wraparound, which can corrupt AQM accounting and drop decisions. The complete series spans generic qdisc accounting and CAKE's classification/split-GSO lifecycle.

### Upstream review state

- The latest backlog-overflow posting located for this audit is Jamal Hadi Salim's net-next **v17 0/4**, posted 2026-12-10: [netdev thread](https://lists.openwall.net/netdev/2026/12/10/).
- It is a four-patch series: classifier result refactor; dedicated split-GSO list iterator; shared backlog-overflow protection and ancestor-room accounting; CAKE flow resolution only after split admission.
- Do not cherry-pick only 3/4 or 4/4. The accounting guard and CAKE split/admission changes must remain coordinated with the two CAKE preparation patches.
- The v17 4/4 discussion still needs a maintainer-confirmed answer for the extra reservation `2 * max(segment_sum, original_len)`. The concern is whether qdisc-lock serialization already prevents the concurrent accounting case that motivated the factor of two. This changes the available ancestor headroom and could cause avoidable split refusals/drops. Do not freeze v17 into the firmware without a newer revision or explicit upstream resolution.
- The series is based on net-next, not the exact OpenWrt Linux 6.18 source. Even after the review issue is resolved, it must be rebased/backported as a complete set onto the exact source used by this branch.

### Review-driven CAKE profiles

Two profiles are now available through manual workflow dispatch:

- `cake-707`: unchanged comparison baseline, including the existing local 730-03 patch.
- `cake-707-no-73003`: same patch set except it does not stage 730-03. This is the first candidate to measure against the baseline in light of Toke's explicit request to drop 730-03 from the per-packet-cost series.

The second profile is not a replacement default. It is an A/B test of the contested optimization. Because PR #27039 is merged into the temporary source tree first, the staging script also removes the imported 730-03 file for this profile, but only after byte-for-byte comparison with the reviewed local patch; an unexpected file causes a hard failure. The v17 backlog-overflow patches are not included in either profile until their review question is resolved and their interaction with the selected 730-03 decision is reconciled.

### 730-03 review concern

The short-GSO whole-aggregate patch reduces segmentation and per-packet work, but changes the granularity at which one flow's bytes can leave the queue. It also adds complex enqueue/dequeue splitting, memory accounting, drop-path and parent-backlog bookkeeping.

On 2026-12-07 Toke Høiland-Jørgensen explicitly requested that this patch be dropped from the per-packet-cost series, describing the complexity as too high for a marginal performance optimization: [review response](https://lists.openwall.net/netdev/2026/12/07/725). The published IPQ8074 comparison in the patch description was only one run per test image; it reported fewer CPU cycles per received packet but does not establish better Moonlight/PCVR tail latency.

Resolution for this branch:

1. Treat 730-03 as an experimental local patch, not an upstream-accepted optimization.
2. Do not rebase or force the backlog-overflow 4/4 patch over it.
3. For the next CAKE candidate, compare a profile without 730-03 against the current profile, then assess whether a simpler redesign can retain any measurable benefit without the complexity Toke objected to.
4. If 730-03 is retained for a candidate, require dedicated GSO/COBALT/drop/memory/ancestor tests and real Quest 3/Moonlight measurements. A throughput or CPU-cycle gain alone is not a pass.

### Integration gates

1. Recheck the netdev thread for v18 or explicit maintainer resolution of the reservation question.
2. Obtain the final complete 4-patch series and record its exact base commit and patch hashes.
3. Reconcile all four patches with `730-03` and `730-01/02/04`; do not force-apply hunks or change the selected `cake-707` baseline silently.
4. Backport to the exact OpenWrt 6.18 source plus PR #26498, PR #27039 and this branch's complete Qualcomm/ath11k patch stack.
5. Run kernel and mac80211 source preflight; full kernel patch application; CAKE-MQ and CAKE qdisc tests; GSO, frame-list, memory-limit, backlog-overflow and parent-qdisc regressions.
6. Build all six device profiles. No device flash until the full build and protected-Wi-Fi checks pass.

## PCVR/gaming acceptance criteria

A candidate is not accepted based only on throughput. Compare against the same firmware, radio channel/width, client placement, QoSmate rates and Moonlight settings. Run at least three repetitions per condition and report median results:

- Loaded RTT p50, p95 and p99 for the LAN/router path and an end-to-end/WAN target.
- Jitter and packet loss.
- CAKE backlog, drops, overlimits and requeues.
- Per-core CPU and softirq use; `/proc/softirqs`, `/proc/interrupts` and `/proc/net/softnet_stat`.
- Moonlight/Quest 3 network latency, decode time, frame pacing, dropped frames and total latency.

Do not accept a candidate that increases p95/p99 latency, creates new packet loss/softnet drops, or causes frame-time spikes beyond run-to-run variation. The detailed test matrix is in `experiments/gaming/CAKE-GAMING-COMPARISON.md`.

## What has changed so far

- New branch created from `integrate/jidu6611-cake-27039`.
- The existing Wi-Fi AP RPS hotplug now retries once after 3 seconds, without enabling the generic packet-steering service or changing wired RPS/XPS.
- Preflight checks the delayed RPS retry.
- GitHub Actions push preflight is enabled for this branch.
- No BDF, regulatory, TX-power, EDMA, ath11k, CAKE kernel patch, QoSmate profile, offload setting or Tailscale setting has been changed by this first integration commit set.
