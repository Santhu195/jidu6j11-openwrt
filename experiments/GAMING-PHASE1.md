# JIDU6611 Gaming Phase 1 experiment

Branch: experiment/gaming-phase1  
Base commit: 9cf612423516ca5e360604bd9cceac473dfb4a20  
Default stage: CAKE_MQ_STAGE=cake-730-all

This branch carries the stability baseline and the staged CAKE_MQ experiment plan in one place. Build 3 is audit-only and is not integrated.

## Protected router configuration

- QoSmate remains the only shaper, with the checked-in live CAKE_MQ profile, current rates, host isolation, DSCP handling, Tailscale and Rubylight rules.
- AdGuard Home and Tailscale package selections, UCI configuration and service enablement remain unchanged.
- Software and hardware flow offload remain disabled.
- packet_steering remains disabled. Wireless RSS/RPS work must not enable it.
- Custom BDF files, custom ath11k patches and the merged FCC regulatory-domain patch remain untouched.
- Existing Wi-Fi RPS, wired XPS, IRQ affinity setup, sysupgrade preservation and wireless configuration remain unchanged.

## Build 1 — stability wave

1. PR #27102 is applied through patches/openwrt as a patch to upstream target/linux/qualcommbe/config-6.18. Both CONFIG_ARM64_ERRATUM_858921=y and CONFIG_ARM_ARCH_TIMER_OOL_WORKAROUND=y are explicitly carried and checked after make defconfig. No upstream Qualcomm config file is replaced by an overlay.
2. PR #24191 replaces the previous local 0366 patch in the same patch-series slot. The previous 0366 file is removed. Patches 0363, 0364, 0365 and 0368 are retained. The replacement addresses stale next_skb use, page-mode final-segment ownership and the linear-packet error path.
3. PR #24658 is conditional on the exact mac80211 backports source. The build checks package version 7.2/release 20, downloads that source, and inspects ath11k/dp_rx.c. If the continuation flag is cached before skb free and the cached value is used afterward, the patch is skipped. Otherwise only the UAF fix is copied into the ath11k series as patch 957, after custom 954/955. The package version and release are never changed. The mac80211 package-prepare step validates quilt ordering and application.

Acceptance: clean patch application, successful JIDU6611 image build, device boot, timer workaround log check, and stability soak before promoting later performance experiments.

Expected boot log check:
arch_timer: Enabling local workaround for ARM erratum 858921

The upstream #27102 report notes that the workaround has not yet been run-tested on an OpenWrt A73 board and adds a small timekeeping-performance cost on affected cores. Treat successful boot and a stability soak as mandatory acceptance gates.

## Build 2 — staged CAKE_MQ performance wave

The exact selected #27039 patch files are stored under experiments/cake-mq. The default stage is cake-730-all, which combines Build 1, the Build 2 benchmark set and all four 730 patches into one firmware build for a single-device test. The individual stages remain available for later isolation if results need attribution.

| Stage | Additional CAKE_MQ patches |
|---|---|
| cake-base | 701-04 and 729 |
| cake-benchmark | 701-04, 729, 708 and 709 |
| cake-730-01 | cake-benchmark set plus 730-01 only |
| cake-730-02 | cake-benchmark set plus 730-02 only |
| cake-730-03 | cake-benchmark set plus 730-03 only |
| cake-730-04 | cake-benchmark set plus 730-04 only |
| cake-730-all | cake-benchmark set plus 730-01, 730-02, 730-03 and 730-04 |

701-04 corrects cake_mq tin selection for forwarded IPv4 traffic with skb priority, relevant to diffserv4. Patch 729 fixes the RCU read-side annotation for sibling access. Patches 708 and 709 are added only at the benchmark stage. The default cake-730-all stage applies all four 730 patches in numeric order in one build, as requested for a single combined test. The individual cake-730-01 through cake-730-04 stages remain available to isolate a regression later.

Patch 707 is deliberately excluded. The wider #27039 series is not cherry-picked: no unrelated GSO, flowtable, PPP or other networking series is imported. The upstream PR's build-tested target is qualcommax/ipq807x, not this qualcommbe/ipq95xx target, so the JIDU6611 build and test remain the gate.

Compare throughput, CPU use, loaded latency and tail latency against Build 1 before accepting any Build 2 result.

## Build 3 — ath11k datapath and recovery (audit only)

PR #26075 and PR #26161 remain on hold. No page-pool conversion, private-ring allocator/lifetime change, RX buffer IDR/table replacement, TX/RX scheduling changes or firmware recovery patch is integrated.

Before any separate future integration, reconcile page-pool ownership with the custom private page-fragment cache in patch 955. Reconcile recovery and reconfiguration with custom patch 954, external-IRQ idempotence and crash-reconfiguration paths. Keep these series out of Build 1 and Build 2.

## Kernel-config validation

The top-level OpenWrt `.config` is not the Linux kernel configuration. The build now checks the two timer-workaround symbols in the generated kernel `.config` after the kernel build, and does not mistake their absence from the root OpenWrt config for a failure.

## Final sequence

QoSmate package closure -> combined Build 1 + Build 2 + all four 730 patches -> verify generated Linux kernel config -> boot and stability soak -> compare throughput, CPU use, loaded latency and tail latency -> isolate individual 730 patches only if results require it -> Build 3 audit only.

Do not flash or promote an image until that exact stage has passed its own build and device acceptance gates.
