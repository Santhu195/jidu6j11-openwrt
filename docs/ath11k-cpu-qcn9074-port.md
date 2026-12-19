# ath11k CPU/RX optimization port for JIDU6611

Status: isolated port staged; the initial failure was traced to a stale-index mac80211 release patch. The branch now uses a guarded post-PR release bump and has explicit patch-integrity, prepared-source and opt-in module-compile gates. Runtime validation remains pending.
Branch: `experiment/ath11k-cpu-qcn9074`
Base: `experiment/gaming` at `e6eb6d5cca650097dae4bc45686e36822807496f`
Upstream source: [OpenWrt PR #26075](https://github.com/openwrt/openwrt/pull/26075), head `a7552e07ab1cf03aa27b61510191a485e547a884`.
RX correctness dependency: [OpenWrt PR #26161](https://github.com/openwrt/openwrt/pull/26161).

## Hardware and scope

Target is JioRouter AX6000 JIDU6611, IPQ9554 SoC with QCN9074 PCI radio. The PR's reported benchmark platform is an IPQ8074/AHB AX3600 and must not be represented as a QCN9074 result.

This first port includes only the RX correctness chain needed by the selected optimizations and the first RX performance tranche. It does not import the full 111-file PR, AHB-specific IRQ behavior, ath12k-only patches, Ethernet encap/TSO/GRO offload, AQL/TXQ scheduling, TX completion batching, or the bare-buffer conversion.

## Imported RX correctness dependency

The RX fix series is carried in dependency order:
- `9695`: trust RX checksum only when hardware validated it.
- `9696`: validate decapped source address against the station.
- `9697`: clear crypto status flags per MSDU.
- `96971`–`96973`: refill handling and RX/TX cookie-ID bounds checks.
- Existing local `96974`: PCI IRQ cleanup; byte-identical to the PR dependency.
- `969751`–`969756`: early MSDU length cleanup, reinjected-buffer DMA direction, RX error bounds, peer-address lifetime, raw MPDU handling, and monitor timer setup.

The existing local `96975` PCI DP-ring IRQ affinity patch remains untouched. Existing local `957`, `958`, and `959` patches also remain untouched; these are not the similarly numbered PR #26161 firmware-recovery patches.

## First RX performance tranche

- `982`: page-pool backing for the RX refill ring.
- `983`: bounded RX buffer-ID table instead of IDR.
- `9908`: receive skb hash from hardware, with raw A-MSDU safeguard.
- `9916`: synchronize cached ring entries once per head read.
- `9917`: prefetch upcoming REO entries and their buffers.
- `9918`: reuse the peer lookup across RX processing.
- `9919`: avoid redundant BH disable/enable in the refill-buffer lock.

These changes remain candidates until successful package preparation, compilation and QCN9074 runtime testing. In particular, `982` changes DMA/page lifetime and must be tested with the local `957` private RXDMA page-frag cache and the existing low-memory ring sizing patch.

## Existing router-specific state preserved

- JIDU BDF files, regulatory patch, Wi-Fi defaults and transmit-power data.
- Local `957` private RXDMA page-frag caches and `958` lazy monitor-buffer allocation.
- Local `959` datapath ring scaling and custom regulatory-domain patch.
- Local `96974` PCI IRQ cleanup and `96975` PCI DP-ring IRQ affinity.
- QoSmate, Tailscale, CAKE-MQ, EDMA/PPE patches and router settings.

No live-router settings are modified by this branch.

## Validation gates

The preflight validates the complete RX path across the local patches and the
prepared backports 7.2 source. For the page-pool/buffer-table combination it
checks ring-sized IDs, reserved ID 0, bounded lookup and return, free-ID
exhaustion, array cleanup/reset under `bufs_lock`, and `kvfree()` only after the
spinlock is released. It then verifies local page-fragment cache drain before
page-pool destruction. The source/module checks target OpenWrt's `mac80211-regular/`
variant directory in `build_dir` (required with `CONFIG_ALL_KMODS=y`, which also prepares `mac80211-smallbuffers/`).
The prepared `ath11k_skb_rxcb` check requires exactly one `sta` pointer and one
`sta_valid` flag in the pinned struct layout; the `9918` patch places them
together instead of assuming the `eth_native` field from a different layout.

1. Run source/kernel/mac80211 patch preflight. Confirm all repository ath11k patches are copied byte-for-byte and the selected page-pool/buffer-table changes are present in prepared source.
2. Run the opt-in compile gate (`[ath11k-compile]` commit marker or `compile_ath11k` workflow input). It compiles mac80211 and verifies `ath11k.ko`, `ath11k_pci.ko` and `ath11k_ahb.ko`; it does not build firmware images.
3. Build all six JioRouter profiles and verify all BDF APK contents and sysupgrade metadata.
4. On hardware, verify both radios, RXDMA/REO counters, monitor start/stop, DMA correctness, memory stability and sustained traffic.
5. Compare CPU/softirq per packet, throughput, packet loss and latency against the exact `e6eb6d5` baseline.
6. Test Quest 3/Moonlight and CAKE under load before promoting the branch.

Do not change packet steering, governor, IRQ affinity, regulatory settings, BDF contents, QoSmate rates/RTT or Tailscale configuration as part of this port.
