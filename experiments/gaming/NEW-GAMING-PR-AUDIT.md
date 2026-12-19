# New gaming branch — PR integration audit

> **Historical snapshot (2026-12-11):** Superseded on newer commits — OpenWrt `main` now ships `0371` for PPE RX skb ownership (replacing closed PR #24191 / old `0366`), local EDMA TX stop/wake-race fix is `0372` on this branch (`9999` on `integrate/new-gaming-changes`), and the older `730-03` whole-GSO-aggregate patch and `731`/`cake-gso-profile` runtime switch have been removed. See `experiments/cake-mq/BACKLOG-OVERFLOW-V17-AUDIT.md` for the 2026-12-19 status.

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
| [openwrt/openwrt#26075](https://github.com/openwrt/openwrt/pull/26075) | Large ath11k/EDMA/PPE per-packet CPU-cost series; draft, 111 files and about 18,000 additions. | Track upstream revisions; do not port the IPQ807x-oriented bundle wholesale to IPQ9554/QCN9074. Any future extraction must be small, independently applicable and tested against the exact target driver. |
| [openwrt/openwrt#27039](https://github.com/openwrt/openwrt/pull/27039) | Generic GSO, CAKE_MQ, flowtable/IFB, firewall4 and PPP series. | Already fetched dynamically by the build workflow. Do not add duplicate local copies. |

### Why #26655 is adapted, not imported wholesale

The existing router policy explicitly sets `network.globals.packet_steering='0'` and disables `/etc/init.d/packet_steering`. The current local hotplug already assigns `RPS=f` to `phy*-ap*`, leaves wired PPE RX RPS at zero, and applies the per-queue XPS masks to WAN/LAN/IFB. Importing #26655's `packet-steering.uc` RSS change and its service reload would therefore be inactive or conflict with this ownership model.

The local three-second retry addresses the relevant timing problem without changing that policy. It must be verified after a Wi-Fi reload and after AP interface recreation: every `rx-*` queue should end with `rps_cpus=f`; wired PPE RX queues should remain `0`; XPS mappings should remain 1,2,4,8.

## CAKE-MQ integration and backlog-overflow plan

### Current branch baseline

The selected firmware profile remains `cake-707`. The retained local CAKE patch set is:

- 701-04 and 701-05
- 707, 708 and 709
- 728-01 and 728-02
- 730-01, 730-02 and 730-04

The disputed 730-03 whole-short-GSO-aggregate optimization and local runtime switch 731 have been removed from this branch. Normal CAKE split-GSO handling remains in effect. The associated helper, init service, UCI profile, first-boot enablement, sysupgrade preservation and capture-script lookups have also been removed.

### Why 730-03 and 731 were removed

On 2026-12-07 Toke Høiland-Jørgensen explicitly requested that the 730-03 short-GSO whole-aggregate patch be dropped from the upstream per-packet-cost series, citing complexity relative to its marginal performance benefit: [review response](https://lists.openwall.net/netdev/2026/12/07/725).

A subsequent review identified a high-severity concern in the memory-reclaim path: splitting a retained aggregate inside `cake_drop()` can increase rather than reduce `buffer_used` when generated segment truesize exceeds the original aggregate charge. This can extend the enqueue reclaim loop and add segmentation/allocation and Cobalt work under the qdisc lock. Additional accounting concerns included `b->packets` and the `buffer_max_used` high-water statistic.

The published performance comparison was performed on an IPQ8074 platform and did not demonstrate a repeatable Moonlight/Quest 3 frame-pacing benefit on this IPQ9554 router. Maintaining a local repair would also create avoidable conflicts with future CAKE split/admission work. Therefore 730-03 is not carried forward, and 731 (which only toggled 730-03) has no remaining purpose.

### 730-04 retained independently

730-04 skips redundant flow dissection for packets belonging to an active flow. It changes the NAT/flow-hash path, not the whole-GSO-aggregate split/dequeue lifecycle. Its patch is retained after 708 and the 730-01/02 prerequisites, but its exact application against the prepared Linux 6.18.66 tree is a mandatory preflight gate. Do not accept fuzzed or failed hunks as success.

### Upstream backlog-overflow series v17

- The latest backlog-overflow posting located for this audit is Jamal Hadi Salim's net-next **v17 0/4**, posted 2026-12-10: [netdev thread](https://lists.openwall.net/netdev/2026/12/10/).
- It includes a CAKE classifier refactor, a dedicated split-GSO list iterator, shared qdisc backlog-overflow protection with ancestor-room accounting, and CAKE flow resolution only after split admission.
- Do not cherry-pick only 3/4 or 4/4. The generic accounting and CAKE preparation/admission changes must remain coordinated.
- The v17 4/4 discussion still needs a maintainer-confirmed answer for the extra reservation `2 * max(segment_sum, original_len)`. The qdisc-lock serialization question changes the ancestor headroom check and could cause avoidable split refusals/drops. Wait for a newer revision or explicit upstream resolution.
- The series is based on net-next, not the exact OpenWrt Linux 6.18.66 source. It must be backported and audited as a complete set.

Removing 730-03 simplifies this integration because there is no special retained-whole-aggregate lifecycle to reconcile. It does not remove the need to review GSO split-list safety, qdisc backlog accounting or parent/ancestor admission.

### Integration gates

1. Recheck netdev for v18 or a maintainer-confirmed resolution of the v17 reservation question.
2. Obtain the final complete four-patch series and record its exact base commit and patch hashes.
3. Reconcile all four patches against Linux 6.18.66 and the retained 701-04/05, 707-709, 728-01/02 and 730-01/02/04 changes. Do not reintroduce 730-03 or 731 implicitly.
4. Run source preflight, full generic/kernel patch application, CAKE-MQ/CAKE qdisc tests, GSO/frame-list/backlog-overflow and parent-qdisc regressions.
5. Build all six device profiles. No device flash until the full build and protected-Wi-Fi checks pass.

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
- Preflight checks the delayed RPS retry and the CAKE runtime-control patch, helper, init service and persistent config.
- GitHub Actions push preflight is enabled for this branch.
- The upstream 730-03 patch remains unchanged; local patch 731 adds only the runtime switch. Default mode is `split-gso`; `balanced` is an explicit controlled-test opt-in.
- No BDF, regulatory, TX-power, EDMA, ath11k, QoSmate rates/classification, offload setting or Tailscale setting has been changed. The separate `integrate/jidu6611-cake-27039` branch remains untouched.
