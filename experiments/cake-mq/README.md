# OpenWrt PR #27039 integration for JIDU6611

The build merges OpenWrt PR #27039 after the JIDU6611 board-support PR #26498. This brings in generic GSO, CAKE-MQ, flowtable/IFB, firewall4 stacked-device, PPP transmit and related Linux 6.18 updates.

The single firmware profile is `cake-707`. **PR #27039 owns the complete CAKE patch stack.** The local `scripts/apply-cake-mq-stage.sh` only verifies the expected PR-owned files and safety properties; it does not copy local patch files or replace PR patches.

The expected PR-owned CAKE stack is:
- 701-04 and 701-05
- 707, 708, 709 and 710
- 728-01 and 728-02
- 730-01 v3, 730-02 and 730-03

Important numbering distinction: the current PR's 730-03 is the active-flow dissection optimisation. The earlier whole-short-GSO-aggregate optimisation was dropped upstream. The old 730-04 active-flow patch in `experiments/cake-mq/` is an archived comparison snapshot only, not a build input. The PR-owned 730-01 includes charged wire-length timing and caps slack by one-eighth of the smallest tin target and 100 us.

The remaining local `.patch` files under `experiments/cake-mq/` are historical review snapshots. They are not copied into OpenWrt and must never be used to overwrite the PR-owned files.

Important runtime scope:

- CAKE-MQ 707 changes how the configured shaper rate is distributed between active TX queues. The PR version includes non-zero flow-weight initialisation and the bounded host-scan fix.
- Flowtable code being present does not enable software or hardware flow offload. Keep both disabled for initial QoSmate/CS4 gaming validation.
- PPP lockless transmit applies only when the relevant PPP path and eligibility conditions are present. The normal DHCP WAN path does not activate it.
- The flowtable bridge/PVID and clsact interactions remain areas for review; do not enable offload just because the PR contains flowtable changes.

## Runtime baseline

The repository image defaults remain 495000/390000 kbit/s, DiffServ4, CAKE-MQ enabled and ingress autorate disabled.

The validated live JIDU6611 A/B baseline is separately 450000/290000 kbit/s with RTT 65 ms, packet steering disabled, the performance CPU governor and IRQ 97 affinity on CPU2. Preserve those live settings during candidate testing; do not replace them with repository defaults. Software/hardware flow offload remains disabled.

## Backlog-overflow work

The latest confirmed backlog-overflow submission located for 2026-12-13 is v17, not v18. It remains gated pending resolution of the reservation and offload-path review concerns. Do not stage it. See [BACKLOG-OVERFLOW-V17-AUDIT.md](BACKLOG-OVERFLOW-V17-AUDIT.md).

Do not merge this branch into the established gaming branch or flash it until source preflight, the full six-device build, built BDF verification and on-router A/B validation succeed.
