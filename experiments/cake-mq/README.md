# OpenWrt PR #27039 integration for JIDU6611

The build now merges OpenWrt PR #27039 into the OpenWrt source after merging the JIDU6611 board-support PR #26498. This imports the complete PR source series, including the generic GSO fixes, CAKE_MQ changes (707/708/709/710/728/730), flowtable and IFB changes, firewall4 stacked-device support, PPP lockless transmit changes, and associated 6.18 refreshes for other targets.

The default `cake-707` profile preserves the original experiment: the full PR is merged and the CAKE-MQ rate-sharing patch 707 is included alongside the refreshed 701-04/701-05/708/709/728/730 CAKE set. The separate `cake-707-no-73003` profile removes the imported PR #27039 730-03 file from the temporary OpenWrt tree (only if it is byte-identical to the reviewed local copy), then omits the local copy as well. This ensures the candidate kernel patch series truly excludes 730-03. Both are experimental integration profiles, not a claim that every feature is useful or active on the JIDU6611.

Important runtime scope:
- CAKE_MQ 707 changes how the configured shaper rate is distributed between active TX queues. It is now enabled in this experimental profile.
- Flowtable code is present, but this does not by itself turn software or hardware flow offload on. Keep offload disabled for the initial QoSmate/CS4 gaming validation; exercise flowtable separately if later enabled.
- PPP lockless transmit only applies when the corresponding PPP data path and eligibility conditions are present. The normal DHCP WAN path does not activate it.
- GSO, multicast and XFRM fixes are generic correctness code and may only exercise on specific packet paths.
- The flowtable bridge-PVID portion has an open review concern in PR #27039 about consistency with the legacy xt_FLOWOFFLOAD path. The router's current offload-disabled baseline limits exposure, but this should be revisited before enabling offload.

The default profile remains `cake-707`, which preserves the existing baseline including local 730-03. A separate `cake-707-no-73003` comparison profile omits only the short-GSO whole-aggregate patch, following Toke Høiland-Jørgensen's request to drop it from the per-packet-cost series. Select it manually through workflow dispatch; it does not replace the default. The backlog-overflow v17 series is not applied in either profile while its reservation review question remains unresolved.

Do not merge this branch into the established gaming branch or flash it until the full source preflight and JIDU6611 build succeed.
