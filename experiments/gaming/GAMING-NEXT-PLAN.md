# JIDU6611 Gaming Next — Development Plan

**Status:** planning baseline only; no functional code changes in this plan commit.  
**Branch:** `integrate/jidu6611-gaming-next`  
**Validated starting commit:** `cdb5e5009dfc1c41b5d2e8afb65fab8d8fda2648`  
**Reference run:** [GitHub Actions #49268517858](https://github.com/Santhu195/jidu6j11-openwrt/actions/runs/49268517858)  
**Reference release:** [snapshot-20261214-cake-707](https://github.com/Santhu195/jidu6j11-openwrt/releases/tag/snapshot-20261214-cake-707)

## 1. Objective and branch discipline

Continue from the successful 14 December 2026 full build, with the goal of improving real JIDU6611 gaming / Moonlight / Quest 3 behaviour: lower loaded-latency tails, less jitter and loss, fewer late/dropped frames, and lower frame-time variance.

This is a separate development line. Do not modify `main`, `integrate/jidu6611-cake-27039`, or `integrate/new-gaming-changes`. Keep the current successful source state as the baseline and introduce one isolated change at a time. Do not flash a candidate merely because its GitHub Actions build passes.

## 2. Verified starting point

The reference run completed successfully with the standard profile. The preflight, package resolution, full build, six JioRouter Wi-Fi APK checks, post-build BDF verification, kernel-config verification and release publishing all passed.

- OpenWrt target: `qualcommbe/ipq95xx`; six device profiles: JIDU6111, JIDU6411, JIDU6611, JIDU6711, JIDU6811 and JIDU6911.
- Build summary: 277 selected packages; four compile workers.
- Release contains six SKU-specific sysupgrade images, six initramfs images and `sha256sums`.
- JIDU6611 sysupgrade image in the release: `openwrt-qualcommbe-ipq95xx-jiorouter_ax6000-jidu6611-squashfs-sysupgrade.bin`.
- Run head: `cdb5e5009dfc1c41b5d2e8afb65fab8d8fda2648`.
- Local baseline branch `integrate/jidu6611-cake-27039` is an ancestor: the tested gaming branch compares 122 commits ahead and zero behind it.
- The merge commit's Sahil parent is `810cfc86d913a05223a00532520b89c299fa5c4d`, a direct child of SahilB69/main `ce75d15bf6e215b9719a8a5b2a6a6a4e878fec56`. The current test base therefore includes that source baseline and its PR #215-based BDF rebuild.

**Important validation boundary:** the run proves that the source can be prepared and all six firmware profiles can be built and packaged. It does not prove that the new image has passed `sysupgrade -T`, boots on the live JIDU6611, survives sustained Wi-Fi use, or improves Quest 3 frame pacing. Those remain explicit gates below.

## 3. Preserve these baseline invariants

### Board data, regulatory and device support

- Preserve both original multi-variant BDF archives byte-for-byte.
- Preserve all twelve active per-SKU IPQ9574 and QCN9074 BDF files, their protected hashes, matching SKU markers and bus descriptors.
- Preserve the custom ath11k regulatory-domain patch, Wi-Fi defaults and the six device/DTS/package mappings.
- Keep the local device-support overlay for OpenWrt PR #26498 while that PR remains unmerged. Remove the overlay only after upstream merge is verified and the exact six device definitions and build output are confirmed in upstream.
- Treat 30 dBm as a board-data/configuration ceiling, not permission to transmit above the legal country/channel EIRP limit. Keep DFS flags and country-specific operation intact.

### Wi-Fi and ath11k

- Retain ath11k patch 957 (private RX page-fragment caches), patch 958 (lazy RXDMA monitor-buffer allocation, aligned byte-for-byte with OpenWrt PR #27480), patch 959 (low-memory datapath-ring scaling), and the existing 96974/96975 IRQ changes.
- Keep the delayed AP-RPS reapply in `files/etc/hotplug.d/net/30-wifi-rps`; verify it after AP creation and Wi-Fi reload.
- Do not move CE1-CE3 or PPDU-end IRQs. Keep `rc.local` limited to the established `txcmpl_*` handling; do not add DP_EXT_IRQ affinity changes.
- Do not enable generic `packet_steering`. Preserve wired PPE RX RPS policy and the reviewed XPS masks. The local AP-RPS policy remains separately owned by the hotplug script.

### QoS, WAN and Tailscale

- Keep QoSmate v1.10.0 as the only shaper, CAKE_MQ and DiffServ4.
- Keep the measured WAN rates at 495000 kbit/s download and 390000 kbit/s upload; do not substitute the older 400 Mbps estimate.
- Keep the four Stage 3 Tailscale CS4 classification rules, hardware/software flow offload disabled, and autorate disabled.
- Preserve the exact live-router Tailscale IPv6 nftables/updater/cron files already required by preflight.
- Do not change these settings while measuring a Wi-Fi/RPS or kernel candidate. A CAKE candidate must use the same rate and classification baseline.

## 4. Work phases

### Phase 0 — Repository and CI hygiene (documentation / workflow only)

1. Correct stale CAKE descriptions in `README.md` and `experiments/gaming/NEW-GAMING-PR-AUDIT.md`. The currently prepared source uses PR #27039's v3 active-flow dissection optimisation as patch 730-03. It does **not** carry the earlier “keep short GSO aggregates whole” optimisation or runtime selector 731. The preflight intentionally rejects those removed lifecycle symbols.
2. Refresh the gaming audit with the exact current patch inventory and this branch's actual starting point.
3. Add `integrate/jidu6611-gaming-next` to the workflow's push-trigger branch list. Keep ordinary pushes preflight-only; require an explicit `[full-build]` marker or deliberate workflow dispatch for a firmware build.
4. Make release tags and “last build hash” lookup branch-aware before running a full build from this branch. The current `snapshot-YYYYMMDD-cake-707` tag is shared across branches and the workflow deletes/recreates that tag; a same-day run from another branch could overwrite the release.
5. Publish the generated build metadata (upstream SHA, PR #26498 SHA, extra-PR SHAs, local commit, build hash and profile) with each release, alongside `sha256sums`. This makes a firmware image traceable to the exact moving OpenWrt/PR inputs.
6. Treat the Actions Node 20 deprecation notices as CI maintenance, not as a router-performance change. Update workflow actions only in an isolated CI commit and confirm their supported major versions.

**Gate:** the workflow can run on this branch without clobbering another branch's release, and a preflight-only push completes.

### Phase 1 — Establish an on-device gaming baseline

Use the current known-good router firmware/configuration as the control. Capture with the existing `capture-gaming-qos` tooling after reviewing the script for read-only behaviour.

Run at least three repeat measurements for each case, with the same router, PC, Quest 3 position, radio channel/width, Moonlight codec, bitrate, refresh rate and game scene:

1. Idle LAN/WAN latency.
2. WAN download loaded.
3. WAN upload loaded.
4. Bidirectional WAN load.
5. Quest 3 / Moonlight normal session.
6. Quest 3 / Moonlight while applying controlled background WAN load.

Record:

- Router/LAN RTT and external RTT: p50, p95 and p99, sample count, jitter and loss.
- `tc -s qdisc` for WAN and IFB: backlog, drops, overlimits, requeues, packets and bytes.
- Per-core CPU, `/proc/softirqs`, `/proc/interrupts` and deltas in `/proc/net/softnet_stat`.
- Wi-Fi channel/width, RSSI, negotiated PHY rate and AP RX queue RPS masks.
- Moonlight network latency, encode/decode time, total latency, frame-time variance, late frames and dropped frames.

Use medians across the three runs and retain raw captures. Do not accept an iperf3 peak-throughput increase as a gaming improvement by itself.

**Gate:** a repeatable baseline is saved, with no unaccounted loss or softnet drops. This becomes the comparator for every candidate.

### Phase 2 — Isolate the AP-RPS delayed-reapply change

Test only the existing delayed AP-RPS reapply. After AP creation and after Wi-Fi reload, confirm each AP `rx-*` queue ends with `rps_cpus=f`. Confirm wired PPE RX queues remain at `0` and existing XPS masks remain unchanged.

Compare CPU/softirq distribution, LAN RTT p95/p99, packet loss, softnet drops and Quest 3 frame pacing against Phase 1. Do not change CAKE, BDFs, IRQ placement, packet steering or offload in this experiment.

**Gate:** no new loss, softnet drops or p95/p99 regression; any CPU distribution improvement must be repeatable. Otherwise revert the RPS change.

### Phase 3 — CAKE-MQ and backlog-accounting research

**Keep the current PR #27039 stack as the control.** The current workflow fetches OpenWrt PR #27039 and #27480 dynamically; do not duplicate their patches locally. The selected CAKE stack is verified by `scripts/apply-cake-mq-stage.sh` and preflight. Patch 730-03 is the active-flow lookup/dissection optimisation in the current series; it is not the previously dropped whole-short-GSO-aggregate patch.

- First benchmark the existing stack on the actual IPQ9554/JIDU6611. The upstream v3 per-packet-cost discussion reported modest CPU changes on an IPQ807x test platform and loaded-latency differences within run-to-run spread; it does not establish a Moonlight/Quest 3 gain on this router.
- Track Jamal Hadi Salim's complete net-next v18 four-patch backlog-overflow series (13 December 2026). It covers CAKE classifier preparation, a dedicated split-GSO iterator, shared qdisc backlog/ancestor-room accounting, and CAKE hash resolution after split admission.
- Do not cherry-pick only the final CAKE patch or only the generic accounting patch. Obtain and pin all four exact patches and their base; inspect the full dependency/order and conflicts against the OpenWrt kernel source plus PR #27039's CAKE changes.
- Keep the v18 work on an isolated candidate commit/branch until review and tests are satisfactory. It is a net-next posting, not part of the current validated firmware build.
- Before considering it for the gaming line, run targeted qdisc/CAKE tests for GSO split-list iteration, backlog saturation/wrap, requeue accounting, ancestor headroom rejection, CAKE_MQ multi-queue behaviour, and relevant parent/child qdisc combinations. Review lock context, skb lifetime/freeing, accounting symmetry and drop/requeue paths.
- Only after that, rebuild all six SKUs and rerun the identical Phase 1/2 measurements.

**Gate:** no accounting mismatch, lock/lifetime issue, unexpected drop or tail-latency/frame-pacing regression. If upstream revises the series, restart from the newest complete revision rather than mixing versions.

### Phase 4 — Ath11k / memory changes

Do not expand the ath11k patch series in the first CAKE experiment. The current six-SKU build already verifies that the BDF packages are populated, and the prepared patch series includes the lazy RXDMA monitor-buffer change.

Separately test monitor start/stop and restart, Wi-Fi AP stability, memory use and long-duration traffic. Verify that lazy monitor allocation does not affect normal station/AP operation and that the low-memory ring sizing does not introduce RX starvation, descriptor errors or firmware recovery events.

Any future page-pool, RXDMA, EDMA or PPE proposal must be small, independently applicable to this IPQ9554/QCN9074 combination, and tested against the exact OpenWrt source and local patch stack. Do not import a large platform-specific ath11k/EDMA series wholesale.

### Phase 5 — Release and device validation

For each candidate that passes its isolated test:

1. Run source preflight and validate the exact OpenWrt base plus PR #26498, #27039 and #27480 commit hashes.
2. Build all six device profiles with the standard variant.
3. Require all six IPQ-Wi-Fi APK checks, exact board-2.bin and package-list checks, protected-BDF hash checks, device/DTS mapping checks and kernel-config verification.
4. Verify the JIDU6611 sysupgrade file checksum and run `sysupgrade -T` against the exact image before any flash.
5. Preserve a known-good recovery image and configuration backup. Flash only the matching JIDU6611 image during a controlled maintenance window; do not use images for other SKU/UART variants.
6. After boot, verify both Wi-Fi radios, 2.4 GHz and QCN9074 5 GHz operation, Tailscale direct connectivity, QoSmate rates/classification, CAKE_MQ counters, and sustained Moonlight/Quest 3 operation.
7. Publish a candidate as tested only after the router-side checks and repeated gaming measurements pass. Otherwise label it build-only and retain the prior known-good release.

## 5. Acceptance criteria

A change is accepted only when all applicable conditions hold:

- No BDF, SKU selector, regulatory, Wi-Fi default or protected-file integrity regression.
- No boot, radio, ath11k recovery, RX descriptor, packet-loss or softnet-drop regression.
- No meaningful p95/p99 latency regression outside baseline run-to-run variation.
- No increase in unexpected CAKE drops/requeues or backlog-accounting anomalies.
- Moonlight/Quest 3 network latency, late/dropped frames or frame-time variance improves reproducibly, or remains statistically indistinguishable with a justified CPU/memory benefit.
- The six-profile build and JIDU6611-specific sysupgrade validation both pass.

## 6. Immediate next actions

1. Make the documentation and branch-safe release/CI changes in small commits.
2. Run preflight-only on this branch.
3. Capture the live-router Phase 1 baseline before changing runtime behaviour.
4. Test the current AP-RPS change in isolation.
5. Benchmark current PR #27039 CAKE-MQ, then evaluate net-next backlog-overflow v18 as a separate full-series candidate.
6. Only then select a code candidate for a new six-SKU full build.

## Upstream references

- [OpenWrt device support PR #26498](https://github.com/openwrt/openwrt/pull/26498)
- [OpenWrt networking / CAKE series PR #27039](https://github.com/openwrt/openwrt/pull/27039)
- [OpenWrt ath11k lazy RXDMA monitor-buffer PR #27480](https://github.com/openwrt/openwrt/pull/27480)
- [CAKE per-packet-cost v3 discussion](https://lists.openwall.net/netdev/2026/12/12/)
- [Qdisc backlog-overflow net-next v18 four-patch series](https://lists.bufferbloat.net/cake/QDISC-BA27.v18.r0.20261213053114%40mojatatu.com/)
