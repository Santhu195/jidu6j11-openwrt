# JIDU6611 Stage 3 validation: PR-owned CAKE-MQ 707 image

The integration workflow builds one profile only: `CAKE_MQ_STAGE=cake-707`. PR #27039 owns the CAKE-MQ patch stack; the local staging script verifies its inventory and does not copy local patch duplicates. The image uses normal CAKE split-GSO handling. The dropped whole-short-GSO-aggregate optimisation and runtime switch 731 are not included.

## Validated live-router A/B baseline — preserve unchanged

The candidate image must be compared with the existing validated live router, not with the repository's factory defaults.

- Download shaper: 450000 kbit/s
- Upload shaper: 290000 kbit/s
- CAKE RTT: 65 ms
- `packet_steering=0`
- CPU frequency governor: `performance`
- IRQ 97 affinity: CPU2 (expected `/proc/irq/97/smp_affinity_list` value: `2`)
- DiffServ4 ingress and egress
- CAKE-MQ enabled
- Ingress autorate disabled
- Software and hardware flow offload disabled

Do not change these settings during preparation, flashing or A/B testing. In particular, do not run UCI writes that reset the live rates, RTT, packet steering, governor or IRQ affinity.

The already-validated baseline observations to compare against are:
- Upload loaded-latency increase remains in single-digit milliseconds.
- Download loaded-latency increase is approximately +3 ms.
- Peak CPU0 softirq utilisation is approximately 40%.
- Quest 3 / Moonlight streaming has the established frame pacing without new stutters or freezes.

These are the supplied live baseline observations; capture fresh measurements before the candidate flash so that the A/B comparison uses the same clients and test conditions.

## Separate repository defaults

The tracked `files/etc/config/qosmate` intentionally remains at:
- Download: 495000 kbit/s
- Upload: 390000 kbit/s
- DiffServ4
- CAKE-MQ enabled

Those are image defaults, not the current live-router A/B values. Do not change them as part of this validation unless a separate repository-default change is explicitly approved.

## Record the live state before flashing

Save a configuration backup and record:

```sh
date
ubus call system board
uci -q show qosmate.settings
uci -q show qosmate.cake
uci -q get network.globals.packet_steering
cat /sys/devices/system/cpu/cpufreq/policy0/scaling_governor
cat /proc/irq/97/smp_affinity_list
tc -d -s qdisc show
nft list ruleset
cat /proc/interrupts
cat /proc/net/softnet_stat
top -bn1
tailscale status
```

Also preserve the four CS4 classifications and confirm each counter increments:

| Rule | Match |
|---|---|
| `Tailscale_Out` | UDP source port 41641 |
| `Tailscale_OCI_Relay` | UDP destination port 4000 |
| `Tailscale_40000` | UDP source port 40000 |
| `Rubylight_Direct` | UDP source `192.168.10.148`, source ports 47998-48010 |

Verify the four QoSmate rules are enabled and counters are active. Confirm the active CAKE qdiscs report CAKE-MQ, DiffServ4 and the 450000/290000 rates with RTT 65 ms. Keep offload disabled.

## After flashing

First verify the live settings were preserved; do not automatically reapply or rewrite them. Then repeat the same measurements at idle, under saturated download, under saturated upload, and during a Moonlight/Quest 3 session over Tailscale.

Record:
- Download and upload goodput.
- Idle and loaded RTT p50/p95/p99, jitter and packet loss.
- CAKE drops, overlimits, memory limit/usage and backlog.
- Router CPU/softirq load and `/proc/net/softnet_stat`.
- IRQ 97 affinity and performance governor state.
- Moonlight latency, dropped frames and freezes.
- Whether the Tailscale connection remains direct or falls back to DERP.

Repeat each workload at least three times with the same client, 5 GHz channel/width, signal strength and WAN test server. Keep the image only if it has stable streaming, no sustained loss or queue stalls, and equal or better tail latency without disturbing the preserved runtime baseline.

The branch remains experimental until the full firmware build, all six built-package checks and on-router validation pass.
