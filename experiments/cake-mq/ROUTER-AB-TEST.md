# JIDU6611 router A/B test: CAKE_MQ 707

## Images

Build both images from the same branch commit and the same OpenWrt source revision:

- Control: `CAKE_MQ_STAGE=cake-730-all`
- Experiment: `CAKE_MQ_STAGE=cake-707`

The experiment must differ only by `707-net-sched-sch_cake-share-the-cake_mq-rate-by-backlog-and-flow-weight.patch`. Do not change the kernel baseline, QoSmate package pins, board data, BDF, ath11k/EDMA patches, CPU affinity, RPS/XPS, Wi-Fi channel/width, or firewall configuration between runs.

Use the currently working router QoSmate settings for both runs (the selected Stage 3 profile is 495000/390000 kbps, DiffServ4, CAKE_MQ enabled). Preserve all four CS4 classifications: UDP source port 41641, UDP destination port 4000, UDP source port 40000, and PC source 192.168.10.148 UDP source ports 47998-48010. Do not enable flow offload for this experiment.

## Before measuring

On each image, save:

```sh
date
ubus call system board
tc -d -s qdisc show
nft list ruleset
cat /proc/interrupts
cat /proc/net/softnet_stat
top -bn1
```

Confirm both qdisc configurations are equivalent: same CAKE_MQ mode, DiffServ4, rate/overhead/RTT/host-isolation settings, and same WAN/IFB attachment. Confirm the four QoSmate CS4 rule counters increase during their corresponding traffic. Confirm software and hardware flow offload remain disabled.

## Repeatable test

For each profile, use the same client, same wired/Wi-Fi path, same 5 GHz channel and width, same Tailscale path (direct or relay), and comparable signal strength.

1. Idle baseline: record 2-3 minutes of ping to the same stable Internet reflector and the local PC.
2. Saturated download: sustain the same download workload while recording ping and CAKE qdisc statistics.
3. Saturated upload: repeat for upload.
4. Concurrent gaming: run the same Moonlight/Quest 3 session over the same Tailscale path while loading the WAN. Record stream latency, dropped frames, freezes and any direct-to-relay transition.
5. Repeat each phase at least three times; alternate control/experiment order where practical to reduce ISP and RF variation.

## Compare

Record the same values for both profiles:

| Metric | Control: cake-730-all | Experiment: cake-707 |
|---|---:|---:|
| Download / upload goodput | | |
| Idle RTT p50 / p95 / p99 | | |
| Loaded RTT p50 / p95 / p99 | | |
| Jitter and packet loss | | |
| CAKE drops / overlimits / backlog | | |
| Router CPU and softirq load | | |
| Moonlight latency / dropped frames | | |
| Tailscale direct / relay status | | |

Keep 707 only if it improves queue fairness or loaded latency consistently without worsening gaming tail latency, CPU/softirq pressure, loss, or stream stability. Higher peak throughput alone is not a pass.

## Rollback

The control image is the existing `cake-730-all` stage. If the 707 image shows regressions, flash the control image and restore the saved router configuration. No runtime command is required to toggle the kernel algorithm; it is compiled into the selected firmware.
