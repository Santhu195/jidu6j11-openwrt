# JIDU6611 ath11k recovery and datapath candidate audit

## Scope and safety baseline

This development branch was created from the successful stable integration branch at:

- Stable branch: `experiment/jidu6j11-remote-streaming-ath11k-pagepool`
- Baseline commit: `c626d4c25f06192333b8a1915dd54d702e8c7c86`

The stable branch is not modified. This branch is an isolated candidate, not a release branch.

Keep unchanged unless a separately reviewed requirement proves otherwise:

- AdGuard Home and Tailscale packages/configuration
- QoSmate 1.9.0 and the CAKE-MQ tuning patches
- Both JIDU BDF files and the IPQ Wi-Fi package release guard
- The six supported JIDU SKU configurations
- Existing EDMA, netifd RSS/RPS, AHB DP IRQ placement, AQL/airtime scheduling and current ath11k datapath patches

Do not add Qualcomm PPE flow offload or #26732. That work is for a different target stack and its hardware offload/shaping path is not a drop-in replacement for the current software QoSmate/CAKE-MQ path.

## A. ath11k firmware-recovery v3 — reliability first

Source: [November 21, 2026 Linux-wireless v3 series](https://lore.kernel.org/linux-wireless/20261121230731.1206043-1-julius@bairaktaris.de/).

The v3 series contains 13 patches. It addresses CE waitqueue lifetime, preservation of registered radios and SRNG allocations across failed recovery, CRASH_FLUSH ordering, WMI command gating during restart, IRQ/NAPI lifecycle, AHB/WCSS shutdown ordering, QMI cleanup, probe unwind ordering, queued QMI-event teardown, restart-work cancellation, and thermal cooling-device lifetime.

### Existing overlap

The stable branch already carries `patches/ath11k/957-wifi-ath11k-make-external-IRQ-control-idempotent.patch`. It makes physical external IRQ mask/unmask transitions conditional on the NAPI lifecycle state for both AHB and PCI. This overlaps the IRQ lifecycle/idempotence portion of recovery v3; do not import a duplicate.

### Do not use the stale PR as the complete series

[OpenWrt PR #26161](https://github.com/openwrt/openwrt/pull/26161) is still a draft and contains an older five-patch subset (954–958). Its older recovery patches 956/957 do not include all later v3 refinements. The author's OpenWrt-oriented fork branch also is not a clean, complete 13-patch port. Do not merge that branch or PR wholesale.

### Porting rule

Port the missing v3 fixes as a coherent, ordered series onto the exact mac80211/backports-7.2 source produced by this repository's `scripts/prepare.sh`. Reconcile the existing local IRQ-idempotence patch rather than duplicating it. The AHB/WCSS/QMI patches touch shared lifecycle code, so patch application must be followed by source-level checks and a focused compile of the affected ath11k objects before any firmware image build.

The series author reports testing on an IPQ8074/AHB Xiaomi AX3600, including nine recovery scenarios and 17 intentional firmware crashes with both radios running as APs. That is useful upstream evidence, but it is not JIDU6611/IPQ9554 validation.

## B. RX page-pool completion — performance candidate

Upstream source: [OpenWrt PR #26075](https://github.com/openwrt/openwrt/pull/26075), specifically patches 9924 and 9925.

Current local implementation already contains:

- `999z01`: page_pool for each RX refill ring (but creates an skb for each posted refill buffer)
- `999z02`: RX buffer ID table/free-ID stack
- `999z17`: CPU-side DMA sync bounded by received descriptor length, including continuation-chain tracking
- `999z18`: chunked RX refill buffer-ID handling

Patch 9924 is a substantial design change: post bare page-pool buffers without constructing an skb per refill slot, then construct skbs only for packets that need them. It changes buffer table representation and the RX reap, merge, error and monitor paths. It must be reviewed as a whole against the current `999z01`, `999z02`, `999z07`, `999z17` and `999z18` implementation; do not transplant individual hunks.

Patch 9925 is complementary but changes device-side DMA recycling semantics: explicitly sync only the device-write portion of a page-pool buffer instead of relying on whole-page `PP_FLAG_DMA_SYNC_DEV`. It depends on the buffer metadata and lifecycle introduced by 9924. Do not apply 9925 alone.

The IPQ8074 profiling numbers in the PR description are workload-specific. Benchmark on the JIDU6611 after correctness, DMA lifetime, monitor/error path and recovery checks pass.

## C. TX completion and ring optimizations — deferred pending rebase

Candidates from #26075:

- 9910: chunk TX completions (up to 16) and batch ID release/accounting
- 9911: read device ring pointers only when needed
- 9915: prefetch completion buffer/table entries

The existing `scripts/verify-ath11k-patches.sh` documents why the corresponding local experimental patches are deferred: the chunked TX completion patch fails hunks against the current pinned backports-7.2 tree after `999z03`; the ring-pointer patch has conflicts after the TXQ patches; the prefetch patch depends on the chunk structure.

Therefore these patches must remain out until they are rebased against the active TXQ and `999z03` implementation, applied in a clean prepared source tree, and covered by updated preflight assertions. Never apply only the hunks that happen to match.

## D. AHB CE interrupt register serialization — prerequisite to CE affinity changes

Source: [November 7, 2026 AHB CE interrupt locking patch](https://lkml.iu.edu/hypermail/linux/kernel/2611.0/22262.html).

This protects the AHB Copy Engine (CE) interrupt-enable register read/modify/write operations with a lock. Concurrent CE interrupt enable/disable operations on separate CPUs can otherwise overwrite each other's bit updates.

This is distinct from local patch `983`: that patch distributes AHB datapath (DP) REO/TX-completion ring interrupt groups; it does not distribute the AHB CE interrupts. The CE serialization patch should be integrated and checked before any future CE IRQ affinity changes. Do not move CE IRQs across CPUs as part of this work before the serialization is in place.

The report describes testing on IPQ8074, not JIDU6611. Integrate it as a narrowly scoped guard with careful conflict review against the recovery v3 changes to `ahb.c` and `ahb.h`.

## Preflight and build gates

1. Run the existing patch-series syntax linter.
2. Prepare the exact pinned OpenWrt/mac80211/backports source.
3. Check patch order, duplicate/colliding filenames, rejected hunks and every ath11k source invariant.
4. Add targeted checks for recovery state transitions, CE ring setup/teardown, QMI cleanup, AHB SSR notifier ordering, CE interrupt locking and page-pool DMA ownership.
5. Compile the affected ath11k AHB and PCI objects (plus supporting mac80211 objects) before considering a complete firmware build.
6. Run the six-SKU preflight and BDF byte-identity checks.
7. Only after all gates pass should a separate, explicitly reviewed commit trigger the expensive six-SKU image build.

The new branch is intentionally not wired into the image-build workflow yet. No firmware image build should be triggered by audit documentation or preflight-workflow changes alone.

## Current status

- [x] Create isolated candidate branch from the known stable SHA.
- [x] Inventory current local patch overlap and preflight-deferred patches.
- [x] Record recovery v3, page-pool, TX and AHB CE candidates with compatibility constraints.
- [ ] Port and validate recovery v3 on the pinned backports-7.2 source.
- [ ] Integrate and validate AHB CE register serialization.
- [ ] Rebase and validate 9924/9925 as a coherent RX lifecycle change.
- [ ] Rebase 9910/9911/9915 only if they can be applied cleanly and proven compatible.
- [ ] Run preflight; no image build until the source checks pass.
