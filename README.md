# OpenWrt snapshots for Jio Router AX6000 (JIDU6J11)

[![Build](https://github.com/Santhu195/jidu6j11-openwrt/actions/workflows/build.yml/badge.svg)](https://github.com/Santhu195/jidu6j11-openwrt/actions/workflows/build.yml)
[![Latest release](https://img.shields.io/github/v/release/Santhu195/jidu6j11-openwrt?label=latest%20snapshot)](https://github.com/Santhu195/jidu6j11-openwrt/releases/latest)

Unofficial daily OpenWrt snapshot builds for the Jio Router AX6000 (JIDU6J11, IPQ9554), covering all six SKUs. Each build adds the device support that isn't in official OpenWrt yet, a few extra patches, and a set of useful packages.

> **Unofficial build.** Not affiliated with Jio or the OpenWrt project. Snapshots are development builds and can break. Flashing firmware can brick your device, so use these images at your own risk.

## Supported SKUs

| SKUs | UART voltage |
|------|--------------|
| 6111, 6411, 6611 | 3.3 V |
| 6711, 6811, 6911 | 1.8 V |

**Flash only the image for your exact SKU.** The SKUs differ in hardware details such as Wi-Fi calibration data and UART voltage, so a wrong image can break Wi-Fi or worse. UART voltage also matters if you ever need a serial adapter for recovery.

The SKUs also differ physically, and not just in the internal hardware:

- **Wi-Fi antennas:** some SKUs have 4 antennas and others have 8.
- **Antenna design and placement:** the antennas differ in design and in where they sit in the case.
- **Heatsink:** the design and size of the heatsink vary between SKUs.

These differences affect Wi-Fi range and thermals, so keep them in mind when comparing results, and include your SKU in any report.

<!-- TODO: add which SKUs have 4 vs 8 antennas -->

<!-- TODO: how to find your SKU (where it is printed on the device) -->

## Downloads

Builds are published on the [Releases page](https://github.com/Santhu195/jidu6j11-openwrt/releases) as `snapshot-YYYYMMDD-RUNID`. The latest 7 releases are kept, and older ones are deleted automatically. Each release contains:

- **Sysupgrade images**, one per SKU. Pick the one that matches your device.
- **SKU-specific `initramfs-uImage.itb` images**, which boot the matching board from RAM. The filename includes the SKU; use only the image for your exact variant.
- **`sha256sums`**, for checking that a download is intact.

GitHub also adds a "Source code" archive to every release. It only holds this repo's files (configs, scripts, patches), not OpenWrt itself.

## Installing

- **Already running OpenWrt on this device:** flash the sysupgrade image for your SKU, either in LuCI (System → Backup / Flash Firmware) or with `sysupgrade`. Back up your configuration first, because snapshots can change config formats and old settings may not carry over cleanly.
- **First install from stock firmware:** see the device-support pull request, [openwrt/openwrt#26498](https://github.com/openwrt/openwrt/pull/26498).

<!-- TODO: stock-firmware install procedure -->

## What's included

- **OpenWrt `main` with device support merged in.** The Jio AX6000 isn't in official snapshots yet, so each build merges [PR #26498](https://github.com/openwrt/openwrt/pull/26498) on top of the current `main`. This goes away once the PR is merged upstream.
- **Custom Wi-Fi board data and driver patches.** Board files in `bdf/` are copied into the `ipq-wifi` package, and ath11k patches in `patches/ath11k/` are added to the mac80211 package. These are changes that can't go upstream or aren't merged yet.
- **iwinfo [PR #51](https://github.com/openwrt/iwinfo/pull/51).** It's downloaded and applied at build time. It adds the IPQ9574 device ID.
- **Home-network services and QoS.** The firmware installs AdGuard Home **1.0.0**, Tailscale **1.104.6**, and both the QoSmate backend and LuCI frontend **1.9.0**. AdGuard Home is built as a target-native OpenWrt Go package, using the official v1.0.0 source and frontend archives with pinned SHA-256 hashes; it is not a manually copied generic Linux binary. The packages-feed pin is the single upstream AdGuard Home update commit `b48e382e28944fab1b6152ec86e5fad983851aa7`, whose only file change updates the package version and its two source/frontend hashes. QoSmate's backend and frontend source commits are independently pinned and verified by `scripts/prepare.sh`. The firmware also includes the CAKE-MQ kernel patches plus `kmod-sched-cake`, IFB, scheduler, CTINFO, RED, NETEM, VETH and `tc-full` support. The build/preflight checks fail if any of these version pins, firewall defaults or required packages disappear. Tailscale remains on its nftables firewall backend. No static `/etc/config/firewall` rootfs overlay is shipped, so an existing custom Tailscale firewall zone/forwarding policy is not overwritten during config-preserving sysupgrade; a clean/factory reset still requires administrator-specific firewall rules to be configured again.
- **Wi-Fi enabled by default on initial setup.** A one-time `uci-defaults` script enables configured radios and interfaces, then records a marker in `/etc/config/system` so later configuration-preserving upgrades do not repeatedly re-enable radios or SSIDs you disabled.
- **Extra packages.** USB storage and network adapters, Wake-on-LAN (command and LuCI page), packet capture with `tcpdump`, Btrfs kernel and userspace tools, VPN and traffic-shaping tools, the QoSmate backend/frontend, CAKE-MQ/IFB scheduler modules, and handy command-line tools are built into the image. The current package selection is in [`config/extra-packages.txt`](config/extra-packages.txt). Kernel modules that aren't in the image can't be installed later, because there is no package feed for these builds yet.

## How the builds work

- The workflow ([`.github/workflows/build.yml`](.github/workflows/build.yml)) runs daily at 02:00 IST (20:30 UTC) and can also be started by hand from the Actions tab. Tick "Build even if nothing changed" to force a build.
- At the start of each run, it resolves the latest OpenWrt `main` commit and pins both preflight and the full image build to that exact SHA. It also checks the device-support PR, the iwinfo PR, every active package-feed revision, and the build configuration. A change in any of those inputs triggers a new build.
- All six SKUs are built in a single run and published together.
- Downloads and compiler output are cached between runs to keep builds fast.

## Repository layout

```
.github/workflows/build.yml          daily build and release workflow
config/
  base.diffconfig                    target and the six device profiles
  extra-packages.txt                 extra packages, one per line
patches/
  openwrt/                           patches for the OpenWrt tree (applied with git am)
  packages/                          patches for packages from the packages feed
  ath11k/                            copied into package/kernel/mac80211/patches/ath11k
bdf/                                 board files, copied into package/firmware/ipq-wifi/src
files/                               files added to the root filesystem
feeds.conf.default.d/                extra package feeds
scripts/
  prepare.sh                         clones OpenWrt, applies PRs and patches, sets up feeds and .config
  gen-release-notes.sh               generates the release notes
```

## Customizing or forking

- **Packages:** edit `config/extra-packages.txt`. A leading `-` removes a package that would otherwise be included.
- **Patches:** add `git format-patch` files to `patches/openwrt/` (numbered, so the order is clear), or to `patches/ath11k/` for the Wi-Fi driver. Keep them with plain LF line endings: add `*.patch -text` to `.gitattributes` so Git doesn't convert them.
- **Device-support PR:** clear `PR_NUMBER` only after [PR #26498](https://github.com/openwrt/openwrt/pull/26498) is merged into OpenWrt `main`.
- **iwinfo PR #51:** this PR is merged into the iwinfo source repository, but OpenWrt `main` still pins an older iwinfo source commit. Keep `IWINFO_PRS=51` until the OpenWrt iwinfo package updates its `PKG_SOURCE_VERSION` to include commit `49e3d3fa4752971deefe3af9c0608fe461a32df9`; then remove the extra patch input.
- **Local build:** run `scripts/prepare.sh` on a machine with the OpenWrt build dependencies, then `cd openwrt && make download && make -j$(nproc)`.

## Help get this merged upstream

The device support in these builds is still waiting to be merged into official OpenWrt in [PR #26498](https://github.com/openwrt/openwrt/pull/26498). If you use these images, please take a look at the PR and leave your feedback on the PR page:

- **Review it.** Comments on the code, device tree and commit messages are welcome.
- **Say if it works for you.** Mention your SKU (6111, 6411, 6611, 6711, 6811 or 6911), the build date, and what you tested.
- **Report what doesn't work.** Include the SKU, the build date and the steps to reproduce, so the problem can be traced to one variant.

Reports from more SKUs show the maintainers that the support has been tested on more than one variant, which helps the PR get merged.

## Reporting problems

Problems with these builds (packages, patches, the workflow) belong in this repo's issues. Bugs in OpenWrt itself or in the device support should be reported upstream, in the OpenWrt project or on PR #26498.

## Credits

Thanks to [@Sandiep](https://github.com/Sandiep) for his initial work and contributions on this project.

Built on [OpenWrt](https://openwrt.org/) and the work of everyone behind its ath11k, qualcommbe and iwinfo code. Patches here keep the licenses of the files they modify, mostly GPL-2.0.


## Consolidated Linux 6.18.65 experiment

The single branch `experiment/jidu6j11-integrated-6.18.65` is based on
`fix/mac80211-ns-common-linux-6.18`. It preserves the tested JIDU6611
device support, ath11k/EDMA changes, CAKE-MQ work, QoSmate v1.9.0, and its
existing PR #38-derived optional FQ-PIE integration.

Preserved package pins:
- AdGuard Home 1.0.0, with unchanged source and frontend SHA256 values.
- Tailscale 1.104.6, with unchanged source SHA256 value.
- QoSmate backend and LuCI frontend remain pinned to v1.9.0.

Selective additions:
- Tailscale upgrade-safe init lifecycle from openwrt/packages#30728.
- AdGuard Home DNS lock-scope fix #8612 and filter reload memory fix #8590,
  backported to the pinned 1.0.0 source.
- DHCP UDP GRO exclusion from openwrt/openwrt#26492.
- Armv8 SHA acceleration for the pinned mbedTLS 3.6.8 package from #25579.
- The RTC config line and Linux 6.18.65 mac80211 namespace guard from #26893.
  The duplicate custom namespace patch is removed; the upstream
  150-sysfs-backport guard is the only implementation.

PR #26668 is deferred. The available JIDU6611 diagnostics showed no dedicated
threaded NAPI workers, so its netifd placement changes are not included
without hardware evidence. See `docs/pr-integration-audit.md` for the
integration rationale and validation gates.
