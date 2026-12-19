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

Builds are published on the [Releases page](https://github.com/Santhu195/jidu6j11-openwrt/releases). The standard profile keeps the existing `snapshot-YYYYMMDD-cake-707` release naming; an optional minimal build uses a separate `-minimal` release suffix.

- **Standard (default):** includes `config/extra-packages.txt`, including Tailscale, QoSmate, AdGuard Home, Etherwake, USB/storage and diagnostic packages baked into the image so they persist across `sysupgrade`.
- **Minimal (manual opt-in):** starts from `config/base.diffconfig` and skips only `config/extra-packages.txt`. It retains the same OpenWrt/PR base, all six device profiles, reviewed BDF files, kernel and ath11k patches, CAKE changes, and rootfs overlays. Install extra packages and `kmod-*` modules on demand with `apk update && apk add ...` (matching `kmods` are kept on GitHub Pages for `7` days).
- **Sysupgrade and initramfs images** are SKU-specific (both listed in the release notes table). Match the exact JIDU SKU and profile before flashing.
- **`sha256sums`**, for checking that a download is intact.

GitHub also adds a "Source code" archive to every release. It only holds this repo's files (configs, scripts, patches), not OpenWrt itself.

## Installing

- **Already running OpenWrt on this device:** flash the sysupgrade image for your SKU, either in LuCI (System → Backup / Flash Firmware) or with `sysupgrade`. Back up your configuration first, because snapshots can change config formats and old settings may not carry over cleanly.
- **First install from stock firmware:** see the device-support pull request, [openwrt/openwrt#26498](https://github.com/openwrt/openwrt/pull/26498).

<!-- TODO: stock-firmware install procedure -->

## What's included

- **OpenWrt `main` with device support merged in.** The Jio AX6000 isn't in official snapshots yet, so each build merges [PR #26498](https://github.com/openwrt/openwrt/pull/26498) on top of the current `main`. This goes away once the PR is merged upstream.
- **Custom Wi-Fi board data and driver patches.** The two original 786 KB IPQ9574 and QCN9074 multi-variant BDF containers remain preserved byte-for-byte as archived calibration sources. The twelve active per-SKU board files now follow SahilB69's [PR #215-based BDF rebuild](https://github.com/SahilB69/jidu6j11-openwrt/commit/810cfc86d913a05223a00532520b89c299fa5c4d): the source commit documents updated regional 5 GHz regulatory entries, per-SKU 2.4/5 GHz CTL tables, QCN9074 target-power limits, preserved DFS radar flags, and refreshed checksums targeting 30 dBm board-data ceilings. All twelve files were independently checked for their exact 131,172-byte size, matching JIDU variant marker, and correct IPQ9574/QCN9074 bus descriptor. Preflight locks the originals, active BDFs, regulatory patch and Wi-Fi defaults; the smoke-build verifies exact `board-2.bin` contents and APK file-list metadata. Actual permitted transmit power remains subject to country-specific regulatory rules. Ath11k patches in `patches/ath11k/` remain layered on top, including per-ring RXDMA page-fragment caches (957), lazy monitor-buffer allocation (958), and datapath ring scaling on systems with 512 MiB RAM or less (959).
- **iwinfo support.** The IPQ9574 device-ID change from [iwinfo PR #51](https://github.com/openwrt/iwinfo/pull/51) is merged upstream. Preparation verifies that `qcom,ipq9574-wifi` exists in the exact iwinfo source revision pinned by OpenWrt; no local PR backport is applied.
- **Patched Wi-Fi regulatory domain.** The custom ath11k regulatory-domain patch is retained byte-for-byte as a separate driver-side change; the refreshed BDF regional tables do not override country-specific legal power limits.
- **Wi-Fi enabled by default.** `uci-defaults/99-enable-wifi` and `hotplug.d/ieee80211/20-enable-wifi` enable pristine default radios on first boot (including late-probing `ath11k` radios) without overwriting user Wi-Fi settings on `sysupgrade`.
- **Router services and QoS.** AdGuard Home 1.0.2 is backported with the security update from [PR #31638](https://github.com/openwrt/packages/pull/31638). Tailscale remains at 1.106.4 and carries the upgrade-cleanup fix from [PR #30728](https://github.com/openwrt/packages/pull/30728), adapted to the current package version. QoSmate is the only default QoS manager and is configured for DiffServ4 and CAKE_MQ at 495000/390000 kbps with all four Stage 3 CS4 rules. The firmware has one CAKE build profile, `cake-707`, with the existing short-GSO optimization compiled in unchanged. A runtime switch selects `balanced` (keep eligible short GSO aggregates whole; default) or `split-gso` (disable that optimization and split at enqueue) using `cake-gso-profile`. The switch is immediate, applies to all CAKE/CAKE_MQ child instances, and persists across reboot and sysupgrade; no firmware reflash or qdisc restart is needed. This is a behavioral A/B control: 730-03 remains present in the kernel, while the new local 731 patch exposes its behavior as a runtime parameter. The backlog-overflow v17 series remains gated pending upstream review. The firmware preflight also requires the four exact laptop-IPv6 nftables/updater/cron files copied from the running router; it deliberately rejects the incomplete old backup. Autorate remains disabled; SQM and QoSify are not selected.

- **SPI-NAND quad mode.** Generic QPIC SPI-NAND backports from [PR #27124](https://github.com/openwrt/openwrt/pull/27124) are included, and the JIDU6J11 DTS declares four-bit RX/TX bus widths. The `qualcommax`-specific patch is excluded because this firmware targets `qualcommbe/ipq95xx`.
- **Ethernet and congestion-control tools.** The full `ethtool-full` userspace variant enables ethtool's netlink and pretty-dump support. The Linux 6.18 generic config already enables `CONFIG_ETHTOOL_NETLINK`, and the Qualcomm EDMA ethtool driver support is retained. `kmod-tcp-bbr` adds BBR with the FQ scheduler module available through `kmod-sched`. The BBR sysctl default applies to TCP connections originated by the router itself; it does not replace congestion control on forwarded client connections such as a laptop-to-phone Moonlight/Tailscale stream.
- **EDMA/PPE and ath11k datapath safeguards.** The existing `0363` safe-NAPI-budget and `0368` EDMA RX IRQ-spreading patches are preserved. OpenWrt main supplies EDMA `0370`; the branch adds dependent `0371` to close TX queue stop/wake races. Ath11k `96974` and `96975` are selectively extracted in dependency order from draft PR #26253. `96975` assigns QCN9074 DP-ring IRQ affinity in the driver; `rc.local` is limited to `txcmpl_*`, while network hotplug owns Wi-Fi AP RPS, wired PPE RX RPS=0, and WAN/LAN/IFB XPS masks 1,2,4,8.
- **New gaming branch experiments.** In `integrate/new-gaming-changes`, the Wi-Fi AP RPS hotplug applies the existing all-CPU mask immediately and retries once after 3 seconds to handle RX queues that appear after the netdevice event. The generic packet-steering service stays disabled. `files/usr/sbin/capture-gaming-qos` records router-side RTT percentiles, jitter, loss, qdisc, CPU/softirq, IRQ and softnet counters for controlled baseline/candidate comparisons. The PR audit and CAKE/Moonlight test matrix are in `experiments/gaming/`. PR #24191 is already the `0367` RX ownership patch; large ath11k bundles and the CAKE backlog-overflow series remain gated pending review and backport validation.
- **Extra packages & `kmods` feed.** USB storage and network support, common filesystems, VPN and traffic-shaping dependencies, SMB filesystem support (`kmod-fs-ksmbd`), batman-adv mesh routing (`kmod-batman-adv` and `batctl-full`), and diagnostic command-line tools are built into the standard image. The `464xlat` package is intentionally omitted: on dual-stack PPPoE connections without DNS64 it can cause `odhcp6c` to repeatedly create `wan_6_4`; `luci-proto-ipv6` remains included. The current list is in [`config/extra-packages.txt`](config/extra-packages.txt). `CONFIG_ALL_KMODS=y` builds all kernel module packages, which the workflow publishes to GitHub Pages (`kmods/<tag>/`) and pre-configures in `/etc/apk/repositories.d/kmods.list` so `apk update && apk add kmod-...` works out of the box once GitHub Pages is enabled for `gh-pages`.

## How the builds work

- The workflow ([`.github/workflows/build.yml`](.github/workflows/build.yml)) runs a source/patch preflight on pushes and before image builds. Preflight checks scripts and package selections, rejects overlay collisions, verifies locked Wi-Fi/BDF files, resolves feeds and package configuration, prepares the Linux kernel patch series, and applies the full ath11k/Wi-Fi patch series without compiling the firmware. A failed preflight blocks the image-build job. Scheduled builds and manual runs use the standard profile by default; a manual `workflow_dispatch` can select `minimal`, and the selected profile is included in the build hash and release identity. Pushes remain preflight-only unless the commit message contains `[full-build]`. A commit tagged `[ath11k-compile]` opts into the isolated QCN9074 ath11k/mac80211 compile gate without starting firmware builds; the equivalent manual `workflow_dispatch` input is `compile_ath11k`.
- It first checks whether anything changed: the OpenWrt `main` commit, the device-support PR, or files in this repo (including the pinned external package revisions and local package patches). If not, it skips the build, so you only get a new release when there is something new.
- All six SKUs are built in a single run and published together.
- OpenWrt source downloads and compiler output use separate reusable caches. The preflight performs its targeted source checks without writing a duplicate download-cache snapshot. The firmware job restores the latest complete download cache and updates it once after the build; the compiler cache is restored and saved separately. OpenWrt's in-tree ccache is explicitly enabled through `CONFIG_DEVEL=y` and `CONFIG_CCACHE=y`, and the build verifies that the ccache binary exists and reports real cache statistics. Large `build_dir` and `staging_dir` trees are deliberately not cached because they are bulky and can become incompatible when the OpenWrt/kernel revision changes.

## Repository layout

```
.github/workflows/build.yml          daily build and release workflow
config/
  base.diffconfig                    target and the six device profiles
  extra-packages.txt                 extra packages, one per line
  external-package-pins.env          exact QoSmate backend/frontend commits
patches/
  openwrt/                           patches for the OpenWrt tree (applied with git am)
  packages/                          patches for packages from the packages feed
  qosmate/                           packaging fixes for the pinned QoSmate backend
  ath11k/                            copied into package/kernel/mac80211/patches/ath11k
bdf/                                 board files, copied into package/firmware/ipq-wifi/src
files/                               files added to the root filesystem
  etc/uci-defaults/                  first-boot Wi-Fi and router-service defaults
feeds.conf.default.d/                additional OpenWrt feed snippets
scripts/
  prepare.sh                         clones OpenWrt, applies PRs and patches, checks out pinned packages, sets up feeds and .config
  preflight.sh                       validates feeds, package resolution, kernel and mac80211 patch application
  verify-protected-wifi.sh           locks BDF, regulatory and custom Wi-Fi files
  protected-wifi.sha1                approved Git blob hashes for protected Wi-Fi files
  gen-release-notes.sh               generates the release notes
```

## Customizing or forking

- **Packages:** edit `config/extra-packages.txt`. A leading `-` removes a package that would otherwise be included. The standalone QoSmate backend and LuCI frontend are checked out at the exact commits in `config/external-package-pins.env`; update those pins deliberately and review the resulting package changes.
- **Patches:** add `git format-patch` files to `patches/openwrt/` (numbered, so the order is clear), or to `patches/ath11k/` for the Wi-Fi driver. Keep them with plain LF line endings: add `*.patch -text` to `.gitattributes` so Git doesn't convert them.
- **After device support is merged upstream:** clear `PR_NUMBER` at the top of `build.yml`, otherwise the build will continue trying to merge an already-integrated PR.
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
