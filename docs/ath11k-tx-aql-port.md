# ath11k TX flow control, AQL and TXQ scheduler port

Status: preflight and full six-profile build verified (run `50152506731`, release retention fixed in `acef253`); synced with `SahilB69/main` (`12a45a2`) and `mac80211-regular` scoping (`CONFIG_ALL_KMODS=y`). Router-side A/B testing remains pending.
Branch: `experiment/ath11k-tx-aql-scheduler`
Base: `experiment/ath11k-cpu-qcn9074-compile-check` at `91b267c33bdc9d9a347b26f6e9bcca93c16da71c`
Upstream source: [OpenWrt PR #26075](https://github.com/openwrt/openwrt/pull/26075), head `a7552e07ab1cf03aa27b61510191a485e547a884`.

## Scope

This is a focused port of ath11k transmit queue and airtime work for JIDU6611 (IPQ9554, integrated IPQ95xx 2.4 GHz radio and QCN9074 PCIe 5 GHz). It retains the existing local RX/page-pool work and the PR #27039 CAKE-MQ integration.

Included ath11k patches:

- `970`–`972`: ring-selector callback prerequisite and custom `wake_tx_queue` with hardware-ring flow control. The WCN6750 queue-mapping behavior in 970 is hardware-specific; it is retained as the prerequisite to the shared callback-signature change in 971 and does not alter IPQ95xx ring selection.
- `973`: return in-flight frames to mac80211 during errors and firmware recovery, releasing their TX status and AQL airtime charges.
- `9731`: station-aware drop/report helpers used by 978, so airtime charges are returned when frames are dropped or TX completion paths cannot resolve the firmware peer. Ethernet encapsulation offload is still disabled.
- `974`: enable mac80211 Airtime Queue Limits (AQL) for ath11k.
- `975`: expose pending TX MSDU counts in `soc_dp_stats`.
- `976` and `979`: report TX/RX airtime and enable mac80211 airtime fairness accounting.
- `977`–`978`: schedule active TXQs in the driver and restart scheduling when TX completions return airtime.
- `980`–`981`: avoid dequeuing when the hardware ring/MSDU-ID pool is full and budget TX completion processing.
- `9811`–`9812`: smooth transient low-rate PPDU reports and derive per-station AQL limits from measured PPDU airtime.
- `984`: batch TX completion peer lookups and skb frees. This is the selected completion-batching optimization for this branch.

The more extensive `9910` per-poll chunk batching patch is deferred. It relies on `ath11k_dp_tx_seg` and `ath11k_dp_tx_complete_seg`, introduced by PR #26075 patch `9902` (TCP TSO batching). Importing `9910` without `9902` would leave an incomplete dependency; importing `9902` would broaden this latency-focused port into TCP segmentation/TSO, which is intentionally excluded. The reviewed `9910` candidate is archived under `experiments/ath11k-tx-aql/`, outside the build patch overlay.

Included mac80211 subsystem prerequisites (renumbered locally as `9000`–`9005` to avoid collisions with existing OpenWrt 514/515 subsystem patches): the HE TXQ memory bound, per-station AQL limit API, 64-bit airtime-estimate arithmetic, A-MPDU estimation flag propagation, safe narrowing/clamping, and band handling for AQL estimation.

## Deliberately excluded

- `519` AQL charge/refund audit counters: excluded to avoid always-on atomic accounting in the packet path. Existing AQL pending-airtime and ath11k pending-MSDU diagnostics remain available.
- `9902`/TSO, Ethernet encapsulation, GRO/TCP aggregation and frame-list offload: outside the latency-focused queue-control scope. `9910` is also deferred because it depends on 9902.

- `985` TCL-ring batching and `986` BH-work TXQ wake batching: follow-up scheduler/throughput optimizations deferred until the first queue-control port is validated.
- PPE/EDMA flow aggregation, AHB-specific IRQ spreading, bare-buffer conversion and ath12k-only changes.

## Expected behavior and limitations

AQL limits estimated airtime queued in the Wi-Fi driver/firmware. It is separate from WAN CAKE shaping. The driver scheduler gives mac80211's per-station/access-category TXQs opportunities to run when airtime becomes available. Hardware ring flow control is intended to leave frames queued in mac80211 when the TCL ring or MSDU-ID pool cannot accept them, rather than dequeuing and dropping them.

The PR's published results are from IPQ8074/AHB testing, not this IPQ9554/QCN9074 PCIe setup. No QCN9074 performance claim is made until this exact combined source compiles and is tested on the router. AQL, fairness and scheduling can change airtime distribution and peak throughput; retain the changes only if the loaded-latency result improves without retries, stalls, packet loss or Moonlight frame-pacing regressions.

## Protected baseline

This branch does not intentionally change CAKE-MQ / PR #27039, QoSmate live rates/RTT/DiffServ, `packet_steering=0`, CPU governor, IRQ affinity, Wi-Fi regulatory settings, BDF files, transmit-power data or Tailscale IPv6 forwarding/recovery files.

Keep software and hardware flow offload disabled during validation so packets continue through the intended CAKE path.

## CI stages and runtime

The workflow separates the fast source/patch preflight from module compilation. Ordinary pushes run only source preparation, Linux/mac80211 patch application, source-symbol checks, package/profile checks and the protected-file audit. The large host/toolchain cache is restored and saved only on compile-only runs; fast preflight runs do not save empty build caches. The cache namespace was bumped to v2 to avoid reusing empty v1 caches created by preflight-only jobs. A commit with `[ath11k-compile]` runs the same preflight first, then invokes `scripts/compile-ath11k-modules.sh` as a separate Actions step so its duration and failure are visible independently.

For compile-only validation, `scripts/prepare.sh` explicitly disables the optional target GDB build (`CONFIG_GDB=n`) before `make defconfig`. GDB is not required to compile the kernel or ath11k modules. This override is conditional on `ATH11K_COMPILE_ONLY=true`; normal firmware builds retain the OpenWrt default. The dedicated compile script calculates worker count from available CPU and RAM (3 GiB per worker), then builds host prerequisites, the IPQ95xx toolchain, the kernel prerequisites and mac80211/ath11k modules. It verifies the three AArch64 ELF modules and matching vermagic; it does not create firmware images.

## Validation gates

1. Run source/patch preflight, including ath11k and subsystem patch inventories, unified-hunk checks, prepared-source symbol checks and byte-for-byte overlay verification.
2. Compile `ath11k.ko`, `ath11k_pci.ko` and `ath11k_ahb.ko` against the exact IPQ95xx kernel configuration. This is a module compile gate, not a firmware build.
3. Run the full six-profile firmware build, BDF APK content checks, kernel-config checks and sysupgrade metadata checks.
4. On hardware, test both radios, station connect/reconnect and remove/add, multiple clients, sustained bidirectional traffic, TCL ring pressure, monitor start/stop and radio/firmware recovery. Inspect `soc_dp_stats`, pending TX MSDUs, `/sys/kernel/debug/ieee80211/phy*/aql`, station airtime, TX retries, dmesg, RXDMA/REO counters and memory stability.
5. A/B against the unchanged live-router baseline. Compare idle and saturated WAN RTT percentiles, Wi-Fi uplink/downlink latency, jitter, loss, CAKE backlog/drops, CPU/softirq and Quest 3/Moonlight frame pacing. Repeat at least three times with the same clients, 5 GHz channel/width, RSSI and test server.

Do not flash this candidate as daily firmware until all build gates and router-side A/B tests pass.
