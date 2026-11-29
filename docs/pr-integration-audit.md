# Integrated PR audit — JIDU6611 Linux 6.18.65

Base: `fix/mac80211-ns-common-linux-6.18` at
`3317c9e4061a5a5b17847b74332a48e5d4b5f2cd`.

One consolidated experiment branch is used. Existing QoSmate v1.9.0
integration, including the optional FQ-PIE changes adapted from
[QoSmate PR #38](https://github.com/hudra0/qosmate/pull/38), is retained.

| Upstream PR | Decision | Scope |
|---|---|---|
| [openwrt/packages#30728](https://github.com/openwrt/packages/pull/30728) | Included | Tailscale init lifecycle; package release 2; source remains 1.104.6 with unchanged SHA256 |
| [AdGuardHome#8612](https://github.com/AdguardTeam/AdGuardHome/pull/8612) | Included | DNS lock-scope fix ported to AdGuard Home 1.0.0 |
| [AdGuardHome#8590](https://github.com/AdguardTeam/AdGuardHome/pull/8590) | Included | Remove forced `debug.FreeOSMemory()` from AdGuard Home 1.0.0 |
| [openwrt#26492](https://github.com/openwrt/openwrt/pull/26492) | Included | Keep DHCP UDP ports 67/68 out of UDP GRO |
| [openwrt#25579](https://github.com/openwrt/openwrt/pull/25579) | Included | Runtime-detected Armv8 SHA-256/SHA-512 acceleration for mbedTLS 3.6.8 |
| [openwrt#26893](https://github.com/openwrt/openwrt/pull/26893) | Selective | Kernel 6.18.65 bump/hash already existed; add RTC config and update the upstream mac80211 150 guard |
| [openwrt#26668](https://github.com/openwrt/openwrt/pull/26668) | Deferred | No threaded NAPI workers were present in supplied JIDU6611 diagnostics; its four-core Qualcomm EDMA/no-NAPI test case showed no placement change |

## Namespace patch reconciliation

The base had a custom subsystem patch changing `wiphy_namespace()`.
PR #26893 updates the upstream `150-sysfs-backport.patch` version guard from
Linux 7.0 to Linux 6.18.65. This experiment uses the upstream guard and removes
the overlapping custom subsystem patch. Source preflight verifies the
prepared backports code contains the `ns_common` callback.

## Exact version preservation

- AdGuard Home stays at 1.0.0; source and frontend SHA256 pins are unchanged.
- Tailscale stays at 1.104.6; its source SHA256 pin is unchanged.
- QoSmate backend and LuCI remain pinned to v1.9.0. Existing FQ-PIE, CAKE-MQ,
  conntrack mark preservation and router-output classification are retained.
- No currently running router service or configuration is changed by these
  source-level integrations.

Source preflight and a full six-SKU firmware build must pass before any image
is treated as flash-ready. Runtime performance benefits require separate
A/B measurements; package and patch inclusion is not proof of a latency gain.


## Integrated branch CI check ownership

For `experiment/jidu6j11-integrated-6.18.65`, source-only checks are owned by
`.github/workflows/preflight.yml` and must pass for the exact commit SHA before
the firmware workflow proceeds. The firmware workflow therefore does not repeat
the same iwinfo, ath11k/mac80211, netifd, EDMA, CAKE, or integrated-backport
source checks. It retains the targeted mac80211 compile gate and the full image
build. The preflight also relies on `scripts/prepare.sh` for QoSmate
classification verification and ath11k patch-series linting, so those checks
are not invoked a second time as standalone workflow steps.

The broad `make download` step was removed from source-preflight: the focused
package and kernel `prepare` targets download what their validations need, and
the firmware job performs its own source download using its restored cache.
