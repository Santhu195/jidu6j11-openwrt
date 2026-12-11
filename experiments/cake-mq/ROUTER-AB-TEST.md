# JIDU6611 Stage 3 validation: single CAKE-MQ 707 image

The integration workflow builds one profile only: `CAKE_MQ_STAGE=cake-707`. There is no separate 730-control image: patches 730-03 and 731 are excluded.

## Selected router profile

- Download shaper: 495000 kbps
- Upload shaper: 390000 kbps
- DiffServ4 ingress and egress
- CAKE_MQ enabled
- Ingress autorate disabled
- Software and hardware flow offload disabled
- Normal CAKE split-GSO handling; no local whole-aggregate GSO override

Preserve all four CS4 classifications and confirm each counter increments:

| Rule | Match |
|---|---|
| `Tailscale_Out` | UDP source port 41641 |
| `Tailscale_OCI_Relay` | UDP destination port 4000 |
| `Tailscale_40000` | UDP source port 40000 |
| `Rubylight_Direct` | UDP source `192.168.10.148`, source ports 47998-48010 |

The live router may retain a local runtime override of 450000/370000 before deployment. The repository image intentionally documents 495000/390000 as its baseline. Treat before/after measurements as end-to-end validation of the new image, not as an isolated test of patch 707.

## Before flashing

Save a configuration backup and record:

```sh
date
ubus call system board
tc -d -s qdisc show
nft list ruleset
cat /proc/interrupts
cat /proc/net/softnet_stat
top -bn1
tailscale status
```

Verify the four QoSmate rules are enabled and counters are active. Confirm the actual CAKE qdisc is CAKE_MQ with DiffServ4 and the intended rates. Keep flow offload disabled.

## After flashing

Repeat the same measurements at idle, under saturated download, under saturated upload, and during a Moonlight/Quest 3 session over Tailscale. Record:

- Download and upload goodput.
- Idle and loaded RTT p50/p95/p99, jitter and packet loss.
- CAKE drops, overlimits and backlog.
- Router CPU/softirq load and `/proc/net/softnet_stat`.
- Moonlight latency, dropped frames and freezes.
- Whether the Tailscale connection remains direct or falls back to DERP.

Repeat each workload at least three times with the same client, 5 GHz channel/width, signal strength and WAN test server. Keep the image only if it has stable streaming, no sustained loss or queue stalls, and acceptable tail latency.

The branch remains experimental until the full firmware build and on-router validation pass.
