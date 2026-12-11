# OpenWrt PR #27039 integration for JIDU6611

The build now merges OpenWrt PR #27039 into the OpenWrt source after merging the JIDU6611 board-support PR #26498. This imports the complete PR source series, including the generic GSO fixes, CAKE_MQ changes (707/708/709/710/728/730), flowtable and IFB changes, firewall4 stacked-device support, PPP lockless transmit changes, and associated 6.18 refreshes for other targets.

The single firmware profile is `cake-707`: the full PR is merged and the CAKE-MQ rate-sharing patch 707 is included alongside the refreshed 701-04/701-05/708/709/728/730 CAKE set. The imported PR #27039 730-03 patch remains byte-for-byte unchanged. A separate local patch, 731, adds a writable kernel parameter that switches the short-GSO behavior at runtime. This avoids compiling and flashing separate images for the two comparison modes.

Important runtime scope:
- CAKE_MQ 707 changes how the configured shaper rate is distributed between active TX queues. It is now enabled in this experimental profile.
- Flowtable code is present, but this does not by itself turn software or hardware flow offload on. Keep offload disabled for the initial QoSmate/CS4 gaming validation; exercise flowtable separately if later enabled.
- PPP lockless transmit only applies when the corresponding PPP data path and eligibility conditions are present. The normal DHCP WAN path does not activate it.
- GSO, multicast and XFRM fixes are generic correctness code and may only exercise on specific packet paths.
- The flowtable bridge-PVID portion has an open review concern in PR #27039 about consistency with the legacy xt_FLOWOFFLOAD path. The router's current offload-disabled baseline limits exposure, but this should be revisited before enabling offload.

The default runtime mode is `balanced` (`keep_short_gso=1`), which preserves the existing 730-03 behavior. Select `split-gso` (`keep_short_gso=0`) to split GSO aggregates at enqueue, providing the runtime behavioral comparison requested by Toke Høiland-Jørgensen without removing the upstream patch from the image. Run `cake-gso-profile show`, `cake-gso-profile split-gso` or `cake-gso-profile balanced`; changes take effect immediately and are persisted in `/etc/config/cake_gso_profile`. No qdisc restart or reboot is needed. The mode is restored at boot before QoSmate starts. The backlog-overflow v17 series remains gated pending review.

Do not merge this branch into the established gaming branch or flash it until the full source preflight and JIDU6611 build succeed.
