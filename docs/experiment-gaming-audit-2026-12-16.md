# JIDU6611 gaming experiment — upstream audit

Audit date: 2026-12-16  
Base branch: `integrate/new-gaming-changes`  
Base commit: `cdb5e5009dfc1c41b5d2e8afb65fab8d8fda2648` (workflow run [49268517858](https://github.com/Santhu195/jidu6j11-openwrt/actions/runs/49268517858) completed successfully)  
Sahil source-of-truth main: `810cfc86d913a05223a00532520b89c299fa5c4d`, identical to the second parent of the base commit; no newer Sahil changes were found in this audit.

This is an isolated experiment. The base branch and live-router settings are not changed.

## Changes added and validated baseline improvements

### ath11k low-memory datapath profile — OpenWrt PR [#27483](https://github.com/openwrt/openwrt/pull/27483)

The exact `959-wifi-ath11k-scale-dp-rings-on-low-memory-systems.patch` from PR #27483 was already present on the protected base branch, byte-for-byte (Git blob SHA `53a2b0793c761708c9fadc156247e28f41d30002`). It was verified and retained, not duplicated or renumbered. The patch selects smaller ath11k TX-completion, REO-destination, RXDMA and monitor-status rings when total RAM is at or below 512 MiB; larger systems retain the original ring sizes.

The PR report tests the same JioRouter AX6000 platform family (JIDU6411, 444,592 kB MemTotal) alongside existing #27477 and #27480 patches. Reported results: +27,096 kB idle MemAvailable; 5 GHz 160 MHz iperf3 TCP UL 1,892 Mbit/s and DL 1,604 Mbit/s; UDP UL 1,901 Mbit/s with 0.082 ms jitter; UDP DL 1,109 Mbit/s with 0.025 ms jitter and 0.0081% loss. It also reports zero RXDMA overflows, zero HAL REO errors, zero TCL ring-full failures, zero miscellaneous TX failures, and clean dmesg. These are PR-reported results, not yet re-run on this branch.

The separate mac80211 `PKG_RELEASE` bump is not duplicated: existing required PR #27480 already changes it from 22 to 23.

### Qualcomm PPE TX-counter underflow and RX skb ownership

OpenWrt `main` now supplies `0366-net-ethernet-qualcomm-ppe-prevent-tx-error-counter-underflow.patch` (Satoshi Ikeuchi; [issue #26054](https://github.com/openwrt/openwrt/issues/26054), [PR #26055](https://github.com/openwrt/openwrt/pull/26055)). It reads the XGMAC total-frame and good-frame counters consecutively and clamps the unsigned subtraction at zero.

That upstream patch already implements the same functional correction as the local 15-Dec candidate previously staged as `0372-net-ethernet-qualcomm-ppe-fix-tx_errors-underflow.patch`. The local duplicate has therefore been removed; only the upstream patch is applied, avoiding a second modification of `ppe_port_get_stats64()`.

The independent PR #24191 RX skb ownership fix remains enabled, with its filename moved from `0366` to `0367` because upstream now owns prefix `0366`. Its patch contents are unchanged. The local EDMA Tx stop/wake-race follow-up remains `0371`.

### QoSmate LuCI frontend

Updated the LuCI pin from `11d717d3...` to `4f4bc567...` (two commits ahead, zero behind). These commits add package-aware UI behavior and replace a stale CRLF Makefile with a package recipe that installs the stats RPC and prevents the script updater from overwriting a package-managed frontend. The backend pin `083ebd48...` already equals QoSmate upstream main and is unchanged.

### Tailscale feed compatibility

Updated the firewall-preserving local package patch and prepare guard for OpenWrt packages feed Tailscale `1.106.5`, bumping the local package release from 1 to 2. The cleanup-on-stop and upgrade handling are retained. The proposed mini/default/full package split is not adopted, preserving the full package's existing functionality.

## Audited and deliberately not duplicated or not adopted

- OpenWrt PR [#27477](https://github.com/openwrt/openwrt/pull/27477): already represented by local ath11k patch 957 with identical patch content. Kept once.
- Existing custom ath11k regulatory patch `959-wifi-ath11k-present-fixed-merged-regulatory-domain.patch` and IRQ patches `96974` / `96975` remain untouched. Preflight now checks for the three required ath11k improvements as a subset, so it does not reject these additional protected patches.
- OpenWrt PR [#27480](https://github.com/openwrt/openwrt/pull/27480): already represented by local patch 958 and included in `EXTRA_PRS`; kept once.
- OpenWrt commits [b29d0ce](https://github.com/openwrt/openwrt/commit/b29d0ce49380a1d75883bcadd373ee19303e43c2) (EDMA RX-ring IRQ affinity) and [c9f0dfb](https://github.com/openwrt/openwrt/commit/c9f0dfbf2b9ba8824dcba0722533f9e070137414) (wake the matching EDMA Tx queue): already in OpenWrt main used by the build. Retain the local 0371 EDMA stop/wake-race follow-up.
- OpenWrt PR [#27039](https://github.com/openwrt/openwrt/pull/27039): already selected as the CAKE/GSO/flowtable/lockless-PPP source in the existing build pipeline. No duplicate cherry-picks or local CAKE replacement.
- OpenWrt PR [#24713](https://github.com/openwrt/openwrt/pull/24713): competing kmalloc-backed RX-buffer allocation approach; overlaps the selected 957 RXDMA-cache implementation and also changes CE allocation. Not mixed into the tested 957/958/959 series. Revisit only with a focused CE-lifetime test on this platform.
- OpenWrt PR [#27381](https://github.com/openwrt/openwrt/pull/27381): RFC/RFT Linux wireless-regdb change. Not adopted because regulatory handling is sensitive and the router's reviewed India/BDF configuration must remain intact.
- OpenWrt PR [#26707](https://github.com/openwrt/openwrt/pull/26707): ath12k PCI interrupt distribution; this router's QCN9074 uses ath11k, so it is not a direct match.
- OpenWrt PR [#27232](https://github.com/openwrt/openwrt/pull/27232): qualcommax-only PPE/EDMA work; not applied to qualcommbe/IPQ95xx.
- OpenWrt PR [#24038](https://github.com/openwrt/openwrt/pull/24038): bridge nft flow offload can change which traffic reaches tc/qdiscs; deferred pending dedicated CAKE/latency validation.
- OpenWrt packages PR [#31748](https://github.com/openwrt/packages/pull/31748): Tailscale variants remain open and can change the default package feature set. Not adopted.
- AdGuard Home is already at 1.0.2 with expected source and frontend hashes in the current packages feed; existing prepare guard skips the redundant backport.
- No Etherwake change was found that warranted a package update in this audit.
- Reviewed JIDU BDFs, regional/regulatory data, device tree, and Tailscale/IPv6 runtime overlays are retained byte-for-byte. No live-router setting is changed.

## Validation still required

1. Run the complete six-profile build from this branch and verify all package/kernel patch gates.
2. Verify built firmware with `sysupgrade -T`, then inspect generated IPQ-Wi-Fi APK contents and all 12 JIDU BDF files.
3. On the router, verify boot and both radios, monitor-mode start/stop, RXDMA/REO/TCL counters, memory stability, sustained 5 GHz throughput, and CAKE latency under load.
4. Repeat Quest 3/Moonlight PCVR and Tailscale direct-path tests before promoting anything out of this experiment.

Do not change live QoSmate rates, RTT, packet steering, governor, IRQ affinity, Wi-Fi regulatory settings, BDF blobs, or running Tailscale/IPv6 configuration as part of this experiment.


## Preflight correction

The first GitHub preflight run (49771828419) reached the patch inventory checks and stopped because the pre-existing protected regulatory patch `patches/ath11k/959-wifi-ath11k-present-fixed-merged-regulatory-domain.patch` lacked a final newline. A single trailing LF was appended; the patch body and hunk content were not altered. The protected-file SHA-1 manifest was refreshed to the new Git blob hash. The next run is the validation of this formatting-only correction.
