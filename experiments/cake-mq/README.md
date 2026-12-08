# CAKE_MQ integration set for JIDU6611

Source: OpenWrt PR #27039, head `ed4c31047200e6ffa766efa5c0eb3d5043af5c2b`.

This directory stages the subset selected for the JIDU6611 6.18 / QoSmate CAKE_MQ profile.

- `701-04`: CAKE_MQ RCU read-side annotation fix (upstream net commit 8c9f86c2f55f).
- `701-05`: prevents forwarded IPv4 skb priority from being mistaken for a CAKE_MQ tin override; important when relying on DiffServ4/DSCP classes.
- `708` and `709`: reduce redundant flow dissection/hash work and avoid an unnecessary dequeue attempt while the shaper holds the head.
- `728-01/02`: fix autorate-ingress byte accounting after ACK filtering and SCTP GSO length accounting. Autorate is currently disabled, and SCTP is not a gaming transport, but both are low-cost correctness fixes; `728-02` also preserves the SCTP branch while the subsequent `730-03` CAKE accounting code is refactored.
- `730-01..04`: timer wakeup slack, per-tin PRNG dithering, bounded short-GSO aggregate handling, and active-flow dissection avoidance. Retained as the existing benchmark profile; compare loaded p95/p99 latency and jitter against the base profile before considering them a gaming improvement.

Optional experiment:
- `707`: alternate cake_mq rate-sharing algorithm. The PR fixes its earlier zero-flow-weight/divide-by-zero and excessive host-scan issues. It redistributes the shared rate according to backlog and bulk-flow weight rather than equally among active TX queues. Select `CAKE_MQ_STAGE=cake-707` to build the same `cake-730-all` profile with only this additional algorithm. The default remains `cake-730-all`, without 707. Compare both on the router before deciding whether to keep it.

Still excluded:
- `710`: debugfs sync-timer tuning; not required for normal operation.
- Flowtable, PPP/PPPoE, multicast routing, XFRM fixed-ID, bridge-PVID, and non-Qualcomm target adaptations are not part of this import.

The selected stage does not enable software or hardware flow offload and does not change JIDU6611 board data, ath11k/EDMA patches, regulatory settings, or QoSmate rules.
