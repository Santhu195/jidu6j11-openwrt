#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail() { echo "::error::$*"; exit 1; }
step() { echo "::group::$*"; }
endstep() { echo "::endgroup::"; }

echo "Preflight commit: $(git rev-parse HEAD)"
echo "Target: ${TARGET:-qualcommbe}/${SUBTARGET:-ipq95xx}"
echo "OpenWrt branch: ${OPENWRT_BRANCH:-main}"
echo "CAKE_MQ experiment stage: ${CAKE_MQ_STAGE:-cake-707}"
echo "Additional OpenWrt PRs: ${EXTRA_PRS:-none}"
echo "iwinfo PRs: ${IWINFO_PRS:-none}"
[[ " ${EXTRA_PRS:-} " == *" 27039 "* ]] || fail "OpenWrt PR #27039 must be included in this integration build"
[[ " ${IWINFO_PRS:-} " == *" 51 "* ]] || fail "iwinfo PR #51 must remain tracked for the IPQ9574 device ID"
case "${CAKE_MQ_STAGE:-cake-707}" in
  cake-707) ;;
  *) fail "Only the integrated cake-707 image is supported; select GSO behavior at runtime" ;;
esac

step "Validate repository scripts and protected Wi-Fi files"
for script in scripts/*.sh; do
  [[ -f "$script" ]] || continue
  bash -n "$script" || fail "Bash syntax error: $script"
done
for script in files/etc/uci-defaults/*; do
  [[ -f "$script" ]] || continue
  sh -n "$script" || fail "Shell syntax error: $script"
done
for script in files/usr/sbin/* files/etc/init.d/*; do
  [[ -f "$script" ]] || continue
  sh -n "$script" || fail "Shell syntax error: $script"
done
scripts/verify-protected-wifi.sh
endstep

step "Validate feeds, package selections and patch inventory"
python3 - <<'PY'
from pathlib import Path
import os, re, sys

root = Path(".")
pkg_file = root / "config/extra-packages.txt"
if not pkg_file.exists():
    sys.exit("config/extra-packages.txt missing")

selected = []
for no, line in enumerate(pkg_file.read_text().splitlines(), 1):
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    token = line.split()[0]
    if token.startswith("-"):
        continue
    if token in selected:
        sys.exit(f"duplicate package selection on line {no}: {token}")
    selected.append(token)

required = {
    "adguardhome", "tailscale", "qosmate", "luci-app-qosmate",
    "etherwake", "kmod-fs-ksmbd", "kmod-batman-adv", "batctl-default", "miniupnpd-nftables", "luci-app-upnp", "464xlat", "kmod-nat46",
    "kmod-nf-conntrack-netlink", "kmod-nft-compat", "kmod-ip6tables",
    "kmod-ipt-ipset", "kmod-ipt-core", "kmod-ipt-conntrack-extra", "kmod-ipt-ipopt",
    "ethtool-full", "kmod-tcp-bbr", "kmod-sched",
    "kmod-sched-core", "kmod-sched-cake", "kmod-ifb"
}
missing = sorted(required - set(selected))
if missing:
    sys.exit("required packages not selected: " + ", ".join(missing))
for forbidden in ("sqm-scripts", "luci-app-sqm", "qosify", "tc-tiny"):
    if forbidden in selected:
        sys.exit(f"conflicting/obsolete package still selected: {forbidden}")

pin_file = root / "config/external-package-pins.env"
if not pin_file.exists():
    sys.exit("pinned external package revisions missing")
pins = {}
for line in pin_file.read_text().splitlines():
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    if "=" not in line:
        sys.exit(f"invalid external package pin: {line}")
    key, value = line.split("=", 1)
    pins[key.strip()] = value.strip()
expected = {"QOSMATE_REPO", "QOSMATE_COMMIT", "QOSMATE_LUCI_REPO", "QOSMATE_LUCI_COMMIT"}
if set(pins) != expected:
    sys.exit("external package pin file must define exactly: " + ", ".join(sorted(expected)))
for key in ("QOSMATE_REPO", "QOSMATE_LUCI_REPO"):
    if not re.fullmatch(r"https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git", pins[key]):
        sys.exit(f"invalid pinned repository URL for {key}: {pins[key]}")
for key in ("QOSMATE_COMMIT", "QOSMATE_LUCI_COMMIT"):
    if not re.fullmatch(r"[0-9a-f]{40}", pins[key]):
        sys.exit(f"{key} must be a full 40-character commit SHA")

for directory in (root / "patches/openwrt", root / "patches/packages",
                  root / "patches/qosmate", root / "tree/target/linux/qualcommbe/patches-6.18",
                  root / "tree/target/linux/generic/backport-6.18",
                  root / "experiments/cake-mq", root / "experiments/stability"):
    if not directory.exists():
        continue
    names = [p.name for p in directory.glob("*.patch")]
    if len(names) != len(set(names)):
        sys.exit(f"duplicate patch filename in {directory}")
    for patch in directory.glob("*.patch"):
        data = patch.read_bytes()
        if not data.startswith((b"From ", b"From: ")):
            sys.exit(f"patch lacks a mail header: {patch}")
        if b"\r\n" in data:
            sys.exit(f"patch contains CRLF line endings: {patch}")
        if data and not data.endswith(b"\n"):
            sys.exit(f"patch lacks final newline: {patch}")
        if patch.parent.name == "qosmate":
            import subprocess
            result = subprocess.run(
                ["git", "apply", "--numstat", str(patch)],
                text=True, capture_output=True
            )
            if result.returncode:
                sys.exit(f"malformed QoSmate patch {patch}: {result.stderr.strip()}")

qc_dir = root / "tree/target/linux/qualcommbe/patches-6.18"
qc_names = [p.name for p in qc_dir.glob("*.patch")]
for prefix in ("0363", "0364", "0365", "0366", "0371"):
    matches = [name for name in qc_names if name.startswith(prefix)]
    if len(matches) != 1:
        sys.exit(f"expected exactly one Qualcomm patch with prefix {prefix}, found {matches}")
if any("do-not-reuse-a-freed-skb" in name for name in qc_names):
    sys.exit("obsolete 0366 is still present; PR #24191 must replace it")

expected_cake = {
    "701-04-v7.4-net-sched-sch_cake-use-rcu_dereference_bh-in-the-cak.patch",
    "701-05-v7.5-net-sched-sch_cake-fix-unintended-tin-override-with-.patch",
    "707-net-sched-sch_cake-share-the-cake_mq-rate-by-backlog-and-flow-weight.patch",
    "708-net-sched-sch_cake-form-the-nat-hash-of-a-plain-IPv4-packet-without-the-dissection.patch",
    "709-net-sched-sch_cake-answer-the-dequeue-after-an-enqueue-while-the-shaper-holds-back.patch",
    "728-01-net-sched-sch_cake-count-the-arriving-packet-in-the-autorate-window.patch",
    "728-02-net-sched-sch_cake-charge-an-SCTP-GSO-packet-by-its-own-segments.patch",
    "730-01-net-sched-sch_cake-give-the-shaper-timer-slack.patch",
    "730-02-net-sched-sch_cake-dither-the-flow-quantum-from-a-per-tin-generator.patch",
    "730-04-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch",
}
cake_dir = root / "experiments/cake-mq"
present_cake = {p.name for p in cake_dir.glob("*.patch")}
cake_stage = os.environ.get("CAKE_MQ_STAGE", "cake-707")
if cake_stage != "cake-707":
    sys.exit("the firmware must use the single cake-707 image")
if present_cake != expected_cake:
    sys.exit("CAKE_MQ source patch inventory is incomplete or unexpected")
dequeue_patch = (cake_dir / "709-net-sched-sch_cake-answer-the-dequeue-after-an-enqueue-while-the-shaper-holds-back.patch").read_text()
if any(token in dequeue_patch for token in (
    "bool same_flow = false, whole = false;",
    "s64 grown_bytes = 0;",
    "u32 adjlen = 0;",
)):
    sys.exit("CAKE 709 still depends on enqueue variables supplied by removed 730-03")
if "q->deq_throttled = false;" not in dequeue_patch:
    sys.exit("CAKE 709 dequeue-throttle state reset is missing")
expected_enqueue_context = (
    "\tktime_t now = ktime_get();\n"
    "+\tu32 enq_qlen = sch->q.qlen;\n"
    " \tstruct cake_tin_data *b;\n"
    " \tstruct cake_flow *flow;\n"
    " \tbool same_flow = false;\n"
)
if expected_enqueue_context not in dequeue_patch:
    sys.exit("CAKE 709 enqueue hunk context is not rebased to the source declaration order")
if "q->config->flow_mode" not in dequeue_patch:
    sys.exit("CAKE 709 enqueue context does not match the cake_mq config layout")
stage_script = (root / "scripts/apply-cake-mq-stage.sh").read_text()
if ('copy_patch "730-04-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch"' not in stage_script or
    'copy_patch "730-03-net-sched-sch_cake-keep-short-GSO-aggregates-whole.patch"' in stage_script or
    'copy_patch "731-net-sched-sch_cake-add-runtime-short-GSO-switch.patch"' in stage_script):
    sys.exit("CAKE patch staging must retain 730-04 and exclude local 730-03/731 runtime patches")
if ('UPSTREAM_730_03="$OPENWRT/target/linux/generic/pending-6.18/730-03-net-sched-sch_cake-keep-short-GSO-aggregates-whole.patch"' not in stage_script or
    'rm -f -- "$UPSTREAM_730_03"' not in stage_script):
    sys.exit("CAKE staging must remove only the exact disputed upstream 730-03 patch")
if ("replace_known_upstream_709_patch\n" not in stage_script or
    'expected_upstream_blob="3a4d4c08054ea771f0d3f44fc4eb9804597720ae"' not in stage_script or
    'copy_patch "709-net-sched-sch_cake-answer-the-dequeue-after-an-enqueue-while-the-shaper-holds-back.patch"' in stage_script):
    sys.exit("CAKE staging must replace only the exact known upstream 709 patch with the local split-GSO-compatible port")
if not (stage_script.index("replace_known_upstream_709_patch() {") <
        stage_script.index("\nreplace_known_upstream_709_patch\n")):
    sys.exit("CAKE 709 replacement function must be defined before its staging call")
if 'temporary="$(mktemp "${destination}.local-port.XXXXXX")"' not in stage_script:
    sys.exit("CAKE 709 replacement must use a unique mktemp file")
if not (stage_script.index('copy_patch "708-net-sched-sch_cake-form-the-nat-hash') <
        stage_script.rindex("\nreplace_known_upstream_709_patch\n") <
        stage_script.index('copy_patch "707-net-sched-sch_cake-share-the-cake_mq-rate')):
    sys.exit("CAKE 709 replacement must remain after NAT-hash 708 and before CAKE-MQ 707")
if stage_script.index('copy_patch "708-net-sched-sch_cake-form-the-nat-hash') > stage_script.index('copy_patch "730-04-net-sched-sch_cake-skip-the-dissection'):
    sys.exit("730-04 must be staged after its NAT-hash prerequisite 708")

removed_runtime_files = (
    root / "files/usr/sbin/cake-gso-profile",
    root / "files/etc/init.d/cake-gso-profile",
    root / "files/etc/config/cake_gso_profile",
)
if any(path.exists() for path in removed_runtime_files):
    sys.exit("obsolete 730-03/731 runtime helper, init service or UCI profile remains")
defaults_text = (root / "files/etc/uci-defaults/98-enable-router-services").read_text()
if "cake-gso-profile" in defaults_text:
    sys.exit("obsolete CAKE GSO runtime service remains in first-boot enablement")
if "/etc/config/cake_gso_profile" in (root / "files/etc/sysupgrade.conf").read_text():
    sys.exit("obsolete CAKE GSO runtime UCI file remains in sysupgrade preservation")
capture_text = (root / "files/usr/sbin/capture-gaming-qos").read_text()
if any(token in capture_text for token in ("cake-gso-profile", "cake_gso_profile", "keep_short_gso")):
    sys.exit("gaming capture script still references removed 730-03/731 runtime telemetry")
import subprocess
patch_check = subprocess.run(["git", "apply", "--numstat",
                              str(cake_dir / "730-04-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch")],
                             text=True, capture_output=True)
if patch_check.returncode:
    sys.exit("malformed retained 730-04 patch: " + patch_check.stderr.strip())

expected_gso = {
    "438-01-v7.4-spi-spi-qpic-snand-move-command-mapping-helper.patch",
    "438-02-v7.4-spi-spi-qpic-snand-add-quad-mode-support.patch",
    "438-03-v7.4-spi-spi-qpic-snand-Handle-Macronix-quad-read-opcode-0x6b.patch",
    "652-v7.4-net-make-room-for-the-tunnel-header-in-skb_segment_list.patch",
    "654-01-v7.4-net-gso-cow-head-on-tcp-fraglist-fallback-to-skb_segment.patch",
    "654-02-v7.4-net-gso-fall-back-to-skb_segment-when-fraglist-cannot-satisfy-checksum.patch",
}
gso_dir = root / "tree/target/linux/generic/backport-6.18"
present_gso = {p.name for p in gso_dir.glob("*.patch")}
if present_gso != expected_gso:
    sys.exit("Generic backport overlay must contain reviewed QPIC 438 and GSO 652/654 fraglist fixes")
if not (root / "experiments/stability/24658-ath11k-dp-rx-msdu-coalesce-uaf.patch").is_file():
    sys.exit("conditional PR #24658 isolated UAF patch source is missing")

qos_text = (root / "files/etc/config/qosmate").read_text()
for option, expected in (("DOWNRATE", "495000"), ("UPRATE", "390000"),
                         ("PRIORITY_QUEUE_INGRESS", "diffserv4"),
                         ("PRIORITY_QUEUE_EGRESS", "diffserv4"), ("USE_MQ", "1")):
    if not re.search(rf"option {option} '{expected}'", qos_text):
        sys.exit(f"QoSmate baseline mismatch: expected {option}={expected}")

required_rules = {
    "Tailscale_Out": ("src_port", "41641"),
    "Tailscale_OCI_Relay": ("dest_port", "4000"),
    "Tailscale_40000": ("src_port", "40000"),
    "Rubylight_Direct": ("src_port", "47998-48010"),
}
for name, (match_key, match_value) in required_rules.items():
    block = re.search(rf"^config rule\s+option name '{name}'(.*?)(?=^config rule|\Z)",
                      qos_text, re.S | re.M)
    if not block:
        sys.exit(f"QoSmate CS4 rule missing: {name}")
    body = block.group(1)
    if (f"list {match_key} '{match_value}'" not in body or
        "option class 'cs4'" not in body or
        "option counter '1'" not in body or
        "option enabled '1'" not in body):
        sys.exit(f"QoSmate CS4 rule is incomplete or misdirected: {name}")

rubylight = re.search(r"^config rule\s+option name 'Rubylight_Direct'(.*?)(?=^config rule|\Z)",
                      qos_text, re.S | re.M)
if not rubylight or "list src_ip '192.168.10.148'" not in rubylight.group(1):
    sys.exit("Rubylight_Direct source IP match changed")
if len(re.findall(r"^config rule", qos_text, re.M)) != 4:
    sys.exit("Stage 3 requires exactly four QoSmate classification rules")

required_ath11k = {
    "954-wifi-ath11k-make-external-IRQ-control-idempotent.patch",
    "955-wifi-ath11k-use-private-page-frag-caches-for-rxdma.patch",
    "959-wifi-ath11k-present-fixed-merged-regulatory-domain.patch",
    "96974-wifi-ath11k-free-the-IRQs-requested-before-a-failure-in-PCI-IRQ-setup.patch",
    "96975-wifi-ath11k-spread-the-DP-ring-interrupts-over-the-CPUs.patch",
    "971-wifi-ath11k-reduce-RAM-footprint-in-low-memory-modes.patch",
}
ath11k_dir = root / "patches/ath11k"
missing_ath11k = sorted(name for name in required_ath11k if not (ath11k_dir / name).is_file())
if missing_ath11k:
    sys.exit("required ath11k patches missing: " + ", ".join(missing_ath11k))

rc_local = (root / "files/etc/rc.local").read_text()
if "txcmpl_" not in rc_local or any(token in rc_local for token in ("DP_EXT_IRQ", "rps_cpus", "xps_cpus")):
    sys.exit("rc.local must contain txcmpl_* affinity only")
hotplug = (root / "files/etc/hotplug.d/net/30-wifi-rps").read_text()
for token in ("phy*-ap*", "set_rx_rps", "set_device_xps", "ifb-wan", 'set_rx_rps "$INTERFACE" f',
              'set_rx_rps "$INTERFACE" 0', "0) mask=1", "1) mask=2", "2) mask=4", "3) mask=8"):
    if token not in hotplug:
        sys.exit("network hotplug missing RPS/XPS behavior: " + token)
if ('PENDING="/var/run/wifi-rps-${INTERFACE}.pending"' not in hotplug or
    "sleep 3" not in hotplug):
    sys.exit("wireless AP RPS delayed reapply is missing")
router_defaults = (root / "files/etc/uci-defaults/97-preserve-router-settings").read_text()
if "network.globals.packet_steering='0'" not in router_defaults:
    sys.exit("packet steering must remain disabled")

required_package_patches = {"0001-adguardhome-1.0.2.patch", "0002-tailscale-upgrade-cleanup.patch"}
package_patch_dir = root / "patches/packages"
missing_package_patches = sorted(name for name in required_package_patches if not (package_patch_dir / name).is_file())
if missing_package_patches:
    sys.exit("required package backports missing: " + ", ".join(missing_package_patches))

print("QoSmate 495/390 and all four CS4 rules validated.")
print("EDMA/ath11k/package changes and queue-steering ownership staged.")
print("Exact live-router Tailscale IPv6 files are required before firmware build.")
print("Local patches have mail headers and LF line endings.")
print("Qualcomm EDMA/PPE patch inventory and single CAKE-MQ 707 profile look consistent.")
PY
endstep

step "Prepare exact OpenWrt source, apply local patches and resolve feeds"
bash scripts/prepare.sh
disputed_cake_patch="openwrt/target/linux/generic/pending-6.18/730-03-net-sched-sch_cake-keep-short-GSO-aggregates-whole.patch"
[[ ! -e "$disputed_cake_patch" ]] || fail "disputed upstream CAKE 730-03 patch remains in the prepared source tree"
scripts/verify-protected-wifi.sh
endstep

step "Verify resolved package and target configuration"
cd "$ROOT/openwrt"
grep -q '^CONFIG_TARGET_qualcommbe=y$' .config || fail "qualcommbe target not selected"
grep -q '^CONFIG_TARGET_qualcommbe_ipq95xx=y$' .config || fail "ipq95xx subtarget not selected"
for pkg in adguardhome tailscale qosmate luci-app-qosmate etherwake kmod-fs-ksmbd kmod-batman-adv batctl-default miniupnpd-nftables luci-app-upnp 464xlat kmod-nat46 kmod-nf-conntrack-netlink kmod-nft-compat kmod-ip6tables kmod-ipt-ipset kmod-ipt-core kmod-ipt-conntrack-extra kmod-ipt-ipopt ethtool-full kmod-tcp-bbr kmod-sched kmod-sched-core kmod-sched-cake kmod-ifb; do
  grep -q "^CONFIG_PACKAGE_${pkg}=y$" .config || fail "required package unresolved: ${pkg}"
done
n="$(grep -cE "^CONFIG_TARGET_DEVICE_${TARGET:-qualcommbe}_${SUBTARGET:-ipq95xx}_DEVICE_.*=y" .config || true)"
[[ "$n" -eq "${EXPECTED_DEVICES:-6}" ]] || fail "expected ${EXPECTED_DEVICES:-6} device profiles, found $n"
grep -q '^CONFIG_ETHTOOL_NETLINK=y$' target/linux/generic/config-6.18 || fail "CONFIG_ETHTOOL_NETLINK is not enabled in Linux 6.18"
if grep -q '^CONFIG_PACKAGE_\(sqm-scripts\|luci-app-sqm\|qosify\|tc-tiny\)=y$' .config; then
  fail "SQM/QoSify/tc-tiny unexpectedly selected"
fi
upnp_defaults="feeds/packages/net/miniupnpd/files/upnpd.config"
[[ -f "$upnp_defaults" ]] || fail "miniupnpd default UCI configuration missing"
grep -Eq '^[[:space:]]*option[[:space:]]+enabled[[:space:]]+0([[:space:]]|$)' "$upnp_defaults" || fail "UPnP daemon must remain disabled by default"
grep -Eq '^[[:space:]]*option[[:space:]]+secure_mode[[:space:]]+1([[:space:]]|$)' "$upnp_defaults" || fail "UPnP secure_mode must remain enabled by default"
xlat_defaults="$ROOT/files/etc/uci-defaults/81-464xlat-default"
[[ -f "$xlat_defaults" ]] || fail "464XLAT first-boot default is missing"
grep -Fq "uci -q set network.iface_464xlat.auto='0'" "$xlat_defaults" || fail "464XLAT interface auto-creation must remain disabled by default"
endstep


step "Check resolved kernel and ath11k patch-series numbering"
python3 - <<'PY'
from pathlib import Path
import sys

directories = {
    "Qualcomm kernel": Path("target/linux/qualcommbe/patches-6.18"),
    "ath11k/mac80211": Path("package/kernel/mac80211/patches/ath11k"),
}
for label, directory in directories.items():
    if not directory.is_dir():
        sys.exit(f"{label} patch directory missing: {directory}")
    seen = {}
    for patch in sorted(directory.glob("*.patch")):
        prefix = patch.name[:4]
        if not prefix.isdigit():
            continue
        if prefix in seen:
            message = f"{label} repeats numeric prefix {prefix}: {seen[prefix]} and {patch.name}"
            if label == "Qualcomm kernel":
                sys.exit(message)
            # The inherited ath11k patch directory already contains upstream
            # and local patches with repeated numeric prefixes. Preserve their
            # established filenames/order; the mac80211 package prepare step
            # below is the authoritative patch-application check.
            print("WARNING: " + message)
        else:
            seen[prefix] = patch.name
    print(f"{label}: {len(seen)} distinct numeric prefixes")
PY
endstep

step "Prepare and apply the complete Linux kernel patch series"
# This extracts and patches the kernel source tree but does not compile it.
make target/linux/prepare -j1 V=s
python3 - <<'PY'
from pathlib import Path
import sys

candidates = list(Path("build_dir").glob("target-*/linux-*/linux-*/net/sched/sch_cake.c"))
if len(candidates) != 1:
    sys.exit(f"expected one prepared sch_cake.c, found {len(candidates)}")
source = candidates[0].read_text()
if "static bool cake_flow_active(" not in source:
    sys.exit("prepared sch_cake.c is missing retained 730-04 active-flow lookup optimization")
if "gso_whole" in source or "cake_gso_dequeue_whole" in source or "cake_split_head(" in source:
    sys.exit("prepared sch_cake.c unexpectedly contains removed 730-03 whole-aggregate split lifecycle")
print("Retained 730-04 is present in prepared sch_cake.c; removed 730-03 lifecycle symbols are absent.")
PY
kernel_config_fragment="target/linux/qualcommbe/config-6.18"
for symbol in CONFIG_ARM64_ERRATUM_858921 CONFIG_ARM_ARCH_TIMER_OOL_WORKAROUND; do
  grep -Fxq "$symbol=y" "$kernel_config_fragment" || fail "Cortex-A73 workaround missing after target-kernel preparation: $symbol"
done
edma_patch_dir="target/linux/qualcommbe/patches-6.18"
[[ -f "$edma_patch_dir/0370-net-ethernet-qualcomm-edma-wake-the-Tx-queue-of-the-completed-ring.patch" ]] || fail "OpenWrt main EDMA 0370 prerequisite missing"
[[ -f "$edma_patch_dir/0371-net-ethernet-qualcomm-edma-close-the-Tx-queue-stop-wake-races.patch" ]] || fail "local EDMA 0371 follow-up missing"
jidu_dts="target/linux/qualcommbe/dts/ipq9554-jiorouter-ax6000-jidu6j11.dtsi"
grep -Fq 'spi-rx-bus-width = <4>;' "$jidu_dts" || fail "JIDU6J11 QPIC RX quad width missing"
grep -Fq 'spi-tx-bus-width = <4>;' "$jidu_dts" || fail "JIDU6J11 QPIC TX quad width missing"
endstep

step "Apply ath11k/mac80211 patches without compiling the package"
# Package prepare applies the full upstream and custom Wi-Fi patch series.
make package/kernel/mac80211/prepare -j1 V=s
endstep

step "Verify AdGuard Home and Tailscale feed sources"
adguard_makefile="package/feeds/packages/adguardhome/Makefile"
tailscale_makefile="package/feeds/packages/tailscale/Makefile"
tailscale_init="package/feeds/packages/tailscale/files/tailscale.init"
grep -Fxq 'PKG_VERSION:=1.0.2' "$adguard_makefile" || fail "AdGuard Home 1.0.2 backport missing"
grep -Fxq 'PKG_VERSION:=1.106.4' "$tailscale_makefile" || fail "Tailscale version changed from 1.106.4"
grep -Fxq 'PKG_RELEASE:=2' "$tailscale_makefile" || fail "Tailscale package release bump missing"
grep -Fq 'service_running || /usr/sbin/tailscaled --cleanup' "$tailscale_init" || fail "Tailscale upgrade cleanup guard missing"
grep -Fq 'procd_set_param file /usr/sbin/tailscaled' "$tailscale_init" || fail "Tailscale procd file watch missing"
grep -Fq 'service_stopped()' "$tailscale_init" || fail "Tailscale cleanup hook missing"
# Download only: verify source URLs and hashes without requiring build_dir host extractors.
make package/feeds/packages/adguardhome/download -j1 V=s
make package/feeds/packages/tailscale/download -j1 V=s
endstep

step "Verify usteer GCC 15 libpcap return-value patch"
usteer_makefile="package/feeds/packages/usteer/Makefile"
usteer_pcap_patch="package/feeds/packages/usteer/patches/100-monitor-check-pcap-results.patch"
grep -Fxq 'PKG_SOURCE_DATE:=2026-05-19' "$usteer_makefile" || fail "usteer source date changed; review the GCC 15 patch"
grep -Fxq 'PKG_SOURCE_VERSION:=7532e1252fb937fe34b6da05e86fd34babd91ef5' "$usteer_makefile" || fail "usteer source revision changed; review the GCC 15 patch"
grep -Fq 'pcap_compile(pcap, &fp' "$usteer_pcap_patch" || fail "usteer pcap_compile return-value check missing"
grep -Fq 'ret = pcap_setfilter(pcap, &fp);' "$usteer_pcap_patch" || fail "usteer pcap_setfilter return-value check missing"
grep -Fq 'ret = pcap_loop(pcap, 0, recv_packet, NULL);' "$usteer_pcap_patch" || fail "usteer pcap_loop return-value check missing"
grep -Fq 'pcap_freecode(&fp);' "$usteer_pcap_patch" || fail "usteer compiled BPF program cleanup missing"
endstep

step "Verify iwinfo PR #51 source-device check"
grep -Eq '^IWINFO_SOURCE_VERSION=[0-9a-f]{40}$' "$ROOT/build-info.env" || fail "iwinfo pinned source revision was not recorded"
grep -Fxq 'IWINFO_IPQ9574_DEVICE_ID_SOURCE=upstream' "$ROOT/build-info.env" ||
  grep -Fxq 'IWINFO_IPQ9574_DEVICE_ID_SOURCE=backport' "$ROOT/build-info.env" ||
  fail "iwinfo PR #51 device-ID source was not verified"
endstep

step "Validate exact Tailscale IPv6 files from the live router"
for path in \
  files/etc/nftables.d/20-ts-laptop-v6-set.nft \
  files/etc/ts-laptop-v6-forward.nft \
  files/usr/sbin/ts-laptop-v6-update \
  files/etc/crontabs/root; do
  [[ -f "$ROOT/$path" ]] || fail "missing exact live-router file: $path"
done
[[ -x "$ROOT/files/usr/sbin/ts-laptop-v6-update" ]] || fail "Tailscale IPv6 updater must be executable"
sh -n "$ROOT/files/usr/sbin/ts-laptop-v6-update"
grep -Eq '^\*/5[[:space:]]+\*[[:space:]]+\*[[:space:]]+\*[[:space:]]+\*[[:space:]]+/usr/sbin/ts-laptop-v6-update([[:space:]]|$)' "$ROOT/files/etc/crontabs/root" || fail "root crontab must run updater every five minutes"
endstep

step "Final protected-file audit"
cd "$ROOT"
scripts/verify-protected-wifi.sh
echo "PRE-FLIGHT PASSED: source and feed preparation, kernel and ath11k patch application, package resolution, device profiles and protected Wi-Fi files. No compilation was run."
endstep
