# OpenWrt PR #27039 integration for JIDU6611

The build merges OpenWrt PR #27039 after the JIDU6611 board-support PR #26498. This brings in generic GSO, CAKE-MQ, flowtable/IFB, firewall4 stacked-device, PPP transmit and related Linux 6.18 updates.

The single firmware profile is `cake-707`. The selected local CAKE patch set is:

- 701-04 and 701-05
- 707, 708 and 709
- 728-01 and 728-02
- 730-01, 730-02 and 730-04

**730-03 and 731 are deliberately excluded.** The 730-03 whole-short-GSO-aggregate optimization adds an alternate split lifecycle and non-trivial dequeue/memory-reclaim accounting. Toke Høiland-Jørgensen requested that it be dropped from the upstream series on 2026-12-07, and subsequent review identified memory-reclaim and accounting risks. We will not maintain a private repair of this optimization in the JIDU6611 firmware. Patch 731 existed only to toggle that behavior and is removed with it.

The firmware therefore uses normal CAKE split-GSO handling. There is no local `keep_short_gso` kernel parameter, `cake-gso-profile` helper, extra init service or UCI profile. The gaming capture script records ordinary qdisc, CPU, IRQ and softnet statistics only.

Important runtime scope:

- CAKE_MQ 707 changes how the configured shaper rate is distributed between active TX queues.
- Flowtable code being present does not enable software or hardware flow offload. Keep offload disabled for initial QoSmate/CS4 gaming validation.
- PPP lockless transmit applies only when the relevant PPP path and eligibility conditions are present. The normal DHCP WAN path does not activate it.
- The flowtable bridge-PVID portion has an open review concern in PR #27039; revisit before enabling offload.

Preserve the documented QoSmate baseline: 495000 kbit/s download, 390000 kbit/s upload, DiffServ4, CAKE_MQ enabled, ingress autorate disabled, and hardware/software flow offload disabled.

The backlog-overflow v17 series remains gated pending review. Removing 730-03 removes the retained-whole-aggregate lifecycle from the CAKE baseline, but the eventual series must still be backported against the exact Linux 6.18 source and tested as a complete set.

Do not merge this branch into the established gaming branch or flash it until source preflight, the full six-device build and on-router validation succeed.
