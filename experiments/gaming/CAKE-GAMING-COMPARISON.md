# CAKE and PCVR comparison protocol

## Purpose

This protocol compares the current JIDU6611 gaming profile with one candidate change at a time. The goal is to improve Moonlight/Quest 3 frame pacing and tail latency, not maximize a short iperf3 peak.

## Keep the baseline fixed

Use the same router build, Wi-Fi regulatory/BDF files, channel/width, client placement, PC power profile, Moonlight codec/bitrate/FPS and Quest 3 settings.

The current QoSmate baseline is:

| Setting | Value |
|---|---|
| Download shaper | 495000 kbit/s |
| Upload shaper | 390000 kbit/s |
| Queue discipline | CAKE_MQ |
| DiffServ | DiffServ4 |
| Hardware/software flow offload | Disabled |
| Autorate | Disabled |

Do not change these values while testing a Wi-Fi/RPS candidate. For CAKE source candidates, keep the same rate and classification settings so only the kernel code changes.

## Candidate isolation

Test in this order, with the same baseline firmware/configuration where possible:

1. **RPS retry only:** delayed second application of `RPS=f` on newly created Wi-Fi AP interfaces. Do not change CAKE patches.
2. **730-03 runtime candidate:** use the same firmware for both modes. The boot and test baseline is `split-gso`; verify it with `cake-gso-profile show`. Test `balanced` only in a controlled maintenance window, under a deliberate high-concurrency memory-pressure workload (multi-stream download plus bidirectional throughput/LibreQoS testing). Capture memory usage, CAKE drops, softirq load and latency while testing, then return to `split-gso`. The `split-gso` mode disables whole-aggregate retention while leaving upstream 730-03 and the rest of CAKE_MQ compiled in. This is a behavioral A/B test without firmware rebuilds, qdisc recreation or reboot.
3. **Backlog-overflow candidate:** only after a newer upstream series or explicit review resolution settles the v17 reservation concern, and after the full four-patch series is reconciled with the 730-03 decision. Build as a separate image; never overwrite the baseline release.
4. **Combined candidate:** only after the isolated RPS and CAKE results are understood. This helps identify interactions.

Do not enable generic packet steering or flow offload during the initial comparison.


### GSO mode safety gate

The default profile is **`split-gso`**. The local 731 switch initializes the kernel parameter to disabled, the UCI conffile persists `split-gso`, and the helper uses the same fallback if the UCI option is absent. The init service applies that setting before QoSmate creates CAKE qdiscs.

This is a risk reduction, not a fix to 730-03: the optimization remains in the kernel and `balanced` remains available as an explicit runtime opt-in. An earlier live `ifb-wan` qdisc capture reported one CAKE-MQ child reaching 15,297,920 bytes against a 15,503,360-byte (15,140 KiB) buffer limit—about 98.7%—with the other children around 12.2–12.4 MB. That makes memory-reclaim behavior worth treating as a live-router concern rather than a purely theoretical stress case.

Do not use `balanced` as the normal boot profile until the 730-03 `cake_drop()` memory-reclaim path has been reviewed/fixed and the accounting concerns are resolved. For any controlled opt-in test, monitor:

```sh
watch -n 1 "tc -s qdisc show dev ifb-wan | grep -E 'parent|memory used|dropped|pk_delay|av_delay'"
```

Stop the test if memory repeatedly reaches the configured limit with drop bursts or softirq stalls. Switching back to `split-gso` disables retention for newly enqueued GSO aggregates; already queued whole aggregates still follow the patch's dequeue-time split handling until they drain.

## Test matrix

Run every cell at least three times. Keep a short idle interval between runs so the router and endpoints return to a similar baseline.

| Test | Duration | Concurrent load | What it isolates |
|---|---:|---|---|
| Idle | 2 min | None | Baseline WLAN/WAN latency |
| Download loaded | 3 min | Saturate WAN download from a wired or controlled endpoint | Downstream queueing |
| Upload loaded | 3 min | Saturate WAN upload | Upstream queueing |
| Bidirectional loaded | 3 min | Sustained upload and download | CPU/softirq contention and queue interaction |
| Moonlight normal | 10 min | Quest 3 streaming, no artificial WAN load | Real frame pacing |
| Moonlight under load | 10 min | Quest 3 streaming plus a controlled background upload/download | Gaming latency under contention |

Keep the PC and Quest 3 on the exact same network/radio arrangement across all runs. Note whether the PC is wired or Wi-Fi, the SSID, channel, width, RSSI, negotiated PHY rate, stream bitrate and refresh rate.

## Metrics to capture

### RTT distribution

Record RTT samples to at least two targets:

- Router/LAN target (for example, the router LAN address) to isolate local wireless/queue delay.
- A stable end-to-end target beyond the ISP gateway to include WAN queueing.

For each run record:

- p50, p95 and p99 RTT in milliseconds.
- Jitter, defined consistently as mean absolute difference between adjacent RTT samples.
- Packet loss percentage and actual sent/received packet counts.

Do not compare only the average RTT. p95/p99 and loss are more important for short frame deadlines.

### Router datapath

Capture before and after each run:

- `tc -s qdisc show` for WAN and IFB qdiscs, including backlog, drops, overlimits, requeues and packet/byte counts.
- `/proc/stat` for per-core CPU use.
- `/proc/softirqs` for NET_RX and NET_TX load.
- `/proc/interrupts` for EDMA and QCN9074 interrupt distribution.
- `/proc/net/softnet_stat` for per-CPU processed, dropped and time-squeeze counters.

The RPS candidate should distribute AP RX softirq work without creating backlog drops. Keep CE1-CE3 and PPDU-end IRQ placement unchanged.

### Moonlight / Quest 3

Record values from the client statistics overlay or log:

- Network latency.
- Host processing and encoding time, where reported.
- Client decode time.
- Total frame/stream latency.
- Average FPS and frame-time variance.
- Dropped frames, late frames and network-related stutter events.

Use the same game/scene and repeatable camera movement. A single quiet desktop scene is not a meaningful stress test.

## Results sheet

Copy this table for every test cell and candidate:

| Metric | Baseline run 1 | Baseline run 2 | Baseline run 3 | Candidate run 1 | Candidate run 2 | Candidate run 3 |
|---|---:|---:|---:|---:|---:|---:|
| RTT p50 (ms) | | | | | | |
| RTT p95 (ms) | | | | | | |
| RTT p99 (ms) | | | | | | |
| Jitter (ms) | | | | | | |
| Packet loss (%) | | | | | | |
| Max CPU core busy (%) | | | | | | |
| NET_RX softirq (%) | | | | | | |
| NET_TX softirq (%) | | | | | | |
| softnet drops delta | | | | | | |
| softnet time-squeeze delta | | | | | | |
| CAKE drops delta | | | | | | |
| CAKE overlimits delta | | | | | | |
| Moonlight network latency (ms) | | | | | | |
| Moonlight decode (ms) | | | | | | |
| Moonlight total latency (ms) | | | | | | |
| Dropped/late frames | | | | | | |

Report the median of the three run values and retain the raw capture files.

## Pass/fail rules

Keep a candidate only when:

- RTT p95/p99 do not regress beyond the normal spread of repeated baseline runs.
- Packet loss, softnet drops and unexpected CAKE drops do not increase.
- Wi-Fi RX work is better distributed without moving CE1-CE3 or PPDU-end interrupts.
- Moonlight/Quest 3 frame pacing, late-frame count or network latency improves or remains statistically indistinguishable from baseline.

A higher iperf3 throughput number alone is not a pass. Revert a candidate that produces p99 spikes, frame-time spikes, new drops or intermittent streaming stalls.
