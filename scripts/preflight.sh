#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail() { echo "::error::$*"; exit 1; }
step() { echo "::group::$*"; }
endstep() { echo "::endgroup::"; }

VARIANT="${VARIANT:-standard}"
case "$VARIANT" in
  standard|minimal) ;;
  *) fail "Unknown VARIANT '$VARIANT' (expected standard or minimal)" ;;
esac

# Source preparation builds OpenWrt host tools. Parallelize it within a
# conservative 3 GiB available-RAM budget per worker.
requested_jobs="${PREFLIGHT_JOBS:-0}"
[[ "$requested_jobs" =~ ^[0-9]+$ ]] || fail "PREFLIGHT_JOBS must be 0 (automatic) or a positive integer"
cpu_jobs="$(nproc)"
available_kb="$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo)"
[[ "$available_kb" =~ ^[0-9]+$ ]] && (( available_kb > 0 )) || fail "Unable to determine available system memory"
memory_jobs=$((available_kb / (3 * 1024 * 1024)))
(( memory_jobs < 1 )) && memory_jobs=1
if (( requested_jobs == 0 )); then
  PREFLIGHT_JOBS="$cpu_jobs"
else
  PREFLIGHT_JOBS="$requested_jobs"
fi
(( PREFLIGHT_JOBS > cpu_jobs )) && PREFLIGHT_JOBS="$cpu_jobs"
(( PREFLIGHT_JOBS > memory_jobs )) && PREFLIGHT_JOBS="$memory_jobs"
(( PREFLIGHT_JOBS < 1 )) && PREFLIGHT_JOBS=1
echo "Preflight workers: $PREFLIGHT_JOBS (CPU limit: $cpu_jobs; RAM limit: $memory_jobs at 3 GiB/worker)"

echo "Preflight commit: $(git rev-parse HEAD)"
echo "Firmware package profile: $VARIANT"
echo "Target: ${TARGET:-qualcommbe}/${SUBTARGET:-ipq95xx}"
echo "OpenWrt branch: ${OPENWRT_BRANCH:-main}"
echo "CAKE_MQ experiment stage: ${CAKE_MQ_STAGE:-cake-707}"
echo "Additional OpenWrt PRs: ${EXTRA_PRS:-none}"
echo "iwinfo: verify merged IPQ9574 device ID in pinned upstream source"
for required_pr in 27039 27480; do
  [[ " ${EXTRA_PRS:-} " == *" ${required_pr} "* ]] || fail "OpenWrt PR #${required_pr} must be included in this integration build"
done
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
    "etherwake", "kmod-fs-ksmbd", "kmod-batman-adv", "batctl-default", "miniupnpd-nftables", "luci-app-upnp", "kmod-nat46",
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

expected_qosmate_revisions = {
    "QOSMATE_COMMIT": "083ebd48c2ff4ab6905dfdaad3058bb35518275c",
    "QOSMATE_LUCI_COMMIT": "11d717d3c1c02a4098098db85f88e39cb91c4051",
}
for key, revision in expected_qosmate_revisions.items():
    if pins[key] != revision:
        sys.exit(f"{key} must remain pinned to reviewed QoSmate v1.10.0 revision {revision}")

# Keep the custom packaging patch independent of retired absolute runtime paths.
qosmate_patch = (root / "patches/qosmate/0001-package-autorate-and-cake-mq-defaults.patch").read_text()
if "/etc/qosmate.d/qosmate-defaults" in qosmate_patch:
    sys.exit("QoSmate packaging patch hardcodes the retired defaults path")
if re.search(r"(?m)^\+[^\n]*[ \t]/etc/qosmate\.sh(?:[ \t]|$)", qosmate_patch):
    sys.exit("QoSmate packaging patch hardcodes the retired /etc/qosmate.sh runtime path")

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
# 9999 is reserved for local Qualcomm follow-ups after the upstream patch series.
# The resolved-tree scan below fails if upstream ever claims this prefix.
for prefix in ("0363", "0364", "0365", "9999"):
    matches = [name for name in qc_names if name.startswith(prefix)]
    if len(matches) != 1:
        sys.exit(f"expected exactly one Qualcomm patch with prefix {prefix}, found {matches}")
if any("do-not-reuse-a-freed-skb" in name for name in qc_names):
    sys.exit("obsolete do-not-reuse-a-freed-skb PPE patch is still present; keep the reviewed RX ownership fix instead")

# Local files under experiments/cake-mq are archived review snapshots only.
# The build uses PR #27039 as its sole source of CAKE patch code.
expected_cake_archive = {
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
present_cake_archive = {p.name for p in cake_dir.glob("*.patch")}
cake_stage = os.environ.get("CAKE_MQ_STAGE", "cake-707")
if cake_stage != "cake-707":
    sys.exit("the firmware must use the single cake-707 image")
if present_cake_archive != expected_cake_archive:
    sys.exit("historical CAKE review-snapshot inventory is incomplete or unexpected")

stage_script = (root / "scripts/apply-cake-mq-stage.sh").read_text()
required_pr_names = {
    "701-04-v7.4-net-sched-sch_cake-use-rcu_dereference_bh-in-the-cak.patch",
    "701-05-v7.5-net-sched-sch_cake-fix-unintended-tin-override-with-.patch",
    "707-net-sched-sch_cake-share-the-cake_mq-rate-by-backlog-and-flow-weight.patch",
    "708-net-sched-sch_cake-form-the-nat-hash-of-a-plain-IPv4-packet-without-the-dissection.patch",
    "709-net-sched-sch_cake-answer-the-dequeue-after-an-enqueue-while-the-shaper-holds-back.patch",
    "710-net-sched-sch_cake-configure-sync_time-via-debugfs.patch",
    "728-01-net-sched-sch_cake-count-the-arriving-packet-in-the-autorate-window.patch",
    "728-02-net-sched-sch_cake-charge-an-SCTP-GSO-packet-by-its-own-segments.patch",
    "730-01-net-sched-sch_cake-give-the-shaper-timer-slack.patch",
    "730-02-net-sched-sch_cake-dither-the-flow-quantum-from-a-per-tin-generator.patch",
    "730-03-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch",
}
missing_pr_names = sorted(name for name in required_pr_names if name not in stage_script)
if missing_pr_names:
    sys.exit("CAKE inventory verifier omits PR #27039 patches: " + ", ".join(missing_pr_names))
if "copy_patch()" in stage_script or "replace_known_upstream_709_patch" in stage_script:
    sys.exit("CAKE staging must verify PR-owned patches, not copy or replace local duplicates")
if "keep-short-GSO-aggregates-whole.patch" not in stage_script:
    sys.exit("CAKE inventory verifier must reject the dropped whole-GSO-aggregate patch")
if any(token not in stage_script for token in ("cake_wire_len", "max_slack", "cparams.target >> 3")):
    sys.exit("CAKE inventory verifier must enforce the safe 730-01 timer-slack implementation")
if any(token not in stage_script for token in ("mq_flow_weight = CAKE_MQ_FLOW_WEIGHT", "CAKE_MQ_HOSTS_FLOWS", "cake_flow_active")):
    sys.exit("CAKE inventory verifier must enforce the reviewed 707 and 730-03 safety fixes")

import subprocess
patch_check = subprocess.run(["git", "apply", "--numstat",
                              str(cake_dir / "730-04-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch")],
                             text=True, capture_output=True)
if patch_check.returncode:
    sys.exit("malformed archived CAKE active-flow reference patch: " + patch_check.stderr.strip())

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
    "957-wifi-ath11k-use-private-page-frag-caches-for-rxdma.patch",
    "958-wifi-ath11k-allocate-rxdma-monitor-buffers-lazily.patch",
    "959-wifi-ath11k-present-fixed-merged-regulatory-domain.patch",
    "959-wifi-ath11k-scale-dp-rings-on-low-memory-systems.patch",
    "96974-wifi-ath11k-free-the-IRQs-requested-before-a-failure-in-PCI-IRQ-setup.patch",
    "96975-wifi-ath11k-spread-the-DP-ring-interrupts-over-the-CPUs.patch",
}
ath11k_dir = root / "patches/ath11k"
missing_ath11k = sorted(name for name in required_ath11k if not (ath11k_dir / name).is_file())
if missing_ath11k:
    sys.exit("required ath11k patches missing: " + ", ".join(missing_ath11k))

lazy_monitor_patch = (ath11k_dir / "958-wifi-ath11k-allocate-rxdma-monitor-buffers-lazily.patch").read_text()
if "ATH11K_FLAG_MONITOR_STARTED" in lazy_monitor_patch:
    sys.exit("ath11k 958 is stale: the pdev-time MONITOR_STARTED condition must be removed")
if "-\tif (ar->ab->hw_params.rxdma1_enable) {" not in lazy_monitor_patch:
    sys.exit("ath11k 958 must remove eager RXDMA monitor-buffer setup from pdev initialization")
if "ath11k_dp_rxdma_mon_buf_ring_setup" not in lazy_monitor_patch:
    sys.exit("ath11k 958 lazy monitor-ring setup entry point is missing")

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

step "Verify QoSmate v1.10.0 installed-path migration metadata"
qosmate_backend="$ROOT/openwrt/package/qosmate"
qosmate_frontend="$ROOT/openwrt/package/luci-app-qosmate"
qosmate_fixups="$qosmate_backend/file_fixups.txt"
qosmate_init="$qosmate_backend/etc/init.d/qosmate"
qosmate_autorate_init="$qosmate_backend/etc/init.d/qosmate-autorate"
qosmate_makefile="$qosmate_backend/Makefile"
qosmate_acl="$qosmate_frontend/root/usr/share/rpcd/acl.d/luci-app-qosmate.json"

[[ -f "$qosmate_fixups" ]] || fail "QoSmate v1.10.0 file_fixups.txt is missing"
qosmate_mappings=(
  "/etc/qosmate.sh=/usr/lib/qosmate/qosmate.sh"
  "/etc/qosmate-autorate.sh=/usr/lib/qosmate/qosmate-autorate.sh"
  "/etc/qosmate-autorate-tc.sh=/usr/lib/qosmate/qosmate-autorate-tc.sh"
  "/etc/config/qosmate=/usr/share/qosmate/qosmate-defaults"
)
for mapping in "${qosmate_mappings[@]}"; do
  grep -Fqx "$mapping" "$qosmate_fixups" || fail "QoSmate path migration mapping missing: $mapping"
done

qosmate_source_files=(
  etc/qosmate.sh
  etc/qosmate-autorate.sh
  etc/qosmate-autorate-tc.sh
  etc/config/qosmate
  etc/init.d/qosmate
  etc/init.d/qosmate-autorate
)
for source_file in "${qosmate_source_files[@]}"; do
  [[ -s "$qosmate_backend/$source_file" ]] || fail "QoSmate v1.10.0 source file missing: $source_file"
done

qosmate_libraries=(
  qosmate-lib-tc.sh
  qosmate-lib-hfsc-hybrid.sh
  qosmate-lib-htb.sh
  qosmate-lib-cake.sh
)
for library in "${qosmate_libraries[@]}"; do
  [[ -s "$qosmate_backend/usr/lib/qosmate/$library" ]] || fail "QoSmate TC library missing: /usr/lib/qosmate/$library"
done

grep -Fq 'QOSMATE_LIB_DIR=/usr/lib/qosmate' "$qosmate_init" || fail "QoSmate main library directory is not /usr/lib/qosmate"
grep -Fq 'QOSMATE_MAIN_SCRIPT=${QOSMATE_LIB_DIR}/qosmate.sh' "$qosmate_init" || fail "QoSmate service does not target /usr/lib/qosmate/qosmate.sh"
grep -Fq 'QOSMATE_DEFAULTS_FILE=/usr/share/qosmate/qosmate-defaults' "$qosmate_init" || fail "QoSmate defaults do not target /usr/share/qosmate/qosmate-defaults"
grep -Fq 'QOSMATE_AUTORATE_SCRIPT=${QOSMATE_LIB_DIR}/qosmate-autorate.sh' "$qosmate_init" || fail "QoSmate autorate path is not under /usr/lib/qosmate"
grep -Fq 'QOSMATE_AUTORATE_TC_SCRIPT=${QOSMATE_LIB_DIR}/qosmate-autorate-tc.sh' "$qosmate_init" || fail "QoSmate autorate TC path is not under /usr/lib/qosmate"
grep -Fq 'AUTORATE_SCRIPT=/usr/lib/qosmate/qosmate-autorate.sh' "$qosmate_autorate_init" || fail "QoSmate autorate service does not target its /usr/lib script"

# The freshly installed v1.10 service performs its first-run migration before sourcing itself again.
grep -Fq 'if [ "$VERSION" = dev ]; then' "$qosmate_init" || fail "QoSmate v1.10 first-run updater guard is missing"
grep -Fq 'update -f || return 1' "$qosmate_init" || fail "QoSmate v1.10 first-run forced migration/update is missing"

# The custom patch must add autorate packaging while relying on v1.10 file-fixup mappings for final paths.
grep -Fq '+jq +coreutils-sleep' "$qosmate_makefile" || fail "QoSmate runtime dependency additions are missing"
grep -Fq './etc/init.d/qosmate-autorate $(1)/etc/init.d/' "$qosmate_makefile" || fail "QoSmate autorate init service is not packaged"
grep -Fq './etc/qosmate-autorate.sh $(1)/etc/' "$qosmate_makefile" || fail "QoSmate autorate daemon is not packaged"
grep -Fq './etc/qosmate-autorate-tc.sh $(1)/etc/' "$qosmate_makefile" || fail "QoSmate autorate TC helper is not packaged"

[[ -f "$qosmate_acl" ]] || fail "QoSmate v1.10 LuCI ACL is missing"
if grep -Fq '"/etc/qosmate.sh"' "$qosmate_acl"; then
  fail "QoSmate LuCI ACL still grants access to the retired /etc/qosmate.sh path"
fi

endstep

disputed_cake_patch="openwrt/target/linux/generic/pending-6.18/730-03-net-sched-sch_cake-keep-short-GSO-aggregates-whole.patch"
[[ ! -e "$disputed_cake_patch" ]] || fail "disputed upstream CAKE 730-03 patch remains in the prepared source tree"
scripts/verify-protected-wifi.sh
endstep

step "Verify resolved package and target configuration"
cd "$ROOT/openwrt"
grep -q '^CONFIG_TARGET_qualcommbe=y$' .config || fail "qualcommbe target not selected"
grep -q '^CONFIG_TARGET_qualcommbe_ipq95xx=y$' .config || fail "ipq95xx subtarget not selected"
grep -Fxq 'CONFIG_TARGET_PER_DEVICE_ROOTFS=y' .config || fail "per-device rootfs is not enabled after defconfig"
if [[ "$VARIANT" == "standard" ]]; then
  for pkg in adguardhome tailscale qosmate luci-app-qosmate etherwake kmod-fs-ksmbd kmod-batman-adv batctl-default miniupnpd-nftables luci-app-upnp kmod-nat46 kmod-nf-conntrack-netlink kmod-nft-compat kmod-ip6tables kmod-ipt-ipset kmod-ipt-core kmod-ipt-conntrack-extra kmod-ipt-ipopt ethtool-full kmod-tcp-bbr kmod-sched kmod-sched-core kmod-sched-cake kmod-ifb; do
    grep -q "^CONFIG_PACKAGE_${pkg}=y$" .config || fail "required package unresolved in standard profile: ${pkg}"
  done
else
  # These router daemons must not leak into the base-only package profile.
  for pkg in adguardhome tailscale qosmate luci-app-qosmate; do
    if grep -q "^CONFIG_PACKAGE_${pkg}=y$" .config; then
      fail "minimal profile unexpectedly selected optional service package: ${pkg}"
    fi
  done
fi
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
make target/linux/prepare -j"${PREFLIGHT_JOBS}" V=s
python3 - <<'PY'
from pathlib import Path
import sys

sources = list(Path("build_dir").glob(
    "target-*/linux-*/linux-*/drivers/net/ethernet/qualcomm/ppe/edma_rx.c"
))
if len(sources) != 1:
    sys.exit(f"expected one prepared Qualcomm edma_rx.c, found {len(sources)}")
source = sources[0].read_text()
required = (
    "skb_head->ip_summed = edma_rx_checksum_verify(rxdesc_pri, skb_head);",
    "next_skb = (struct sk_buff *)EDMA_RXDESC_OPAQUE_GET(next_rxdesc_pri);",
)
for token in required:
    if token not in source:
        sys.exit("upstream Qualcomm PPE RX ownership fix is missing: " + token)
start = source.find("static bool edma_rx_handle_linear_packets(")
end = source.find("\n}\n", start) if start >= 0 else -1
if start < 0 or end < 0:
    sys.exit("cannot locate prepared edma_rx_handle_linear_packets()")
if "dev_kfree_skb_any(skb)" in source[start:end]:
    sys.exit("linear RX helper still frees an skb owned by the reap loop")
print("Upstream Qualcomm PPE 0371 RX ownership fix applied and verified in edma_rx.c.")
PY
python3 - <<'PY'
from pathlib import Path
import sys

details = Path("target/linux/generic/kernel-6.18")
version_line = next(
    (line for line in details.read_text().splitlines()
     if line.strip().startswith("LINUX_VERSION-6.18") and "=" in line),
    None,
)
if version_line is None:
    sys.exit("cannot determine Linux 6.18 stable version from target/linux/generic/kernel-6.18")
version_suffix = version_line.split("=", 1)[1].strip()
if not version_suffix.startswith(".") or not version_suffix[1:].isdigit():
    sys.exit(f"unrecognised Linux 6.18 stable version suffix: {version_suffix!r}")
sublevel = int(version_suffix[1:])

if sublevel >= 68:
    redundant_patches = (
        Path("target/linux/generic/backport-6.18/654-01-v7.4-net-gso-cow-head-on-tcp-fraglist-fallback-to-skb_segment.patch"),
        Path("target/linux/generic/backport-6.18/654-02-v7.4-net-gso-fall-back-to-skb_segment-when-fraglist-cannot-satisfy-checksum.patch"),
    )
    remaining = [str(path) for path in redundant_patches if path.exists()]
    if remaining:
        sys.exit("redundant TCP GSO backports remain in the prepared kernel tree: " + ", ".join(remaining))

    headers = list(Path("build_dir").glob(
        "target-*/linux-*/linux-*/include/net/gso.h"
    ))
    if len(headers) != 1:
        sys.exit(f"expected one prepared include/net/gso.h, found {len(headers)}")
    header = headers[0].read_text()
    for symbol in ("skb_gso_fraglist_ok(", "can_checksum_protocol(features, proto)"):
        if symbol not in header:
            sys.exit(f"Linux 6.18.{sublevel} include/net/gso.h is missing upstream helper token: {symbol}")

    checks = {
        "net/ipv4/tcp_offload.c": "tcp4_gso_segment",
        "net/ipv6/tcpv6_offload.c": "tcp6_gso_segment",
    }
    for relative, function in checks.items():
        candidates = list(Path("build_dir").glob(
            f"target-*/linux-*/linux-*/{relative}"
        ))
        if len(candidates) != 1:
            sys.exit(f"expected one prepared {relative}, found {len(candidates)}")
        source = candidates[0].read_text()
        start = source.find(f"static struct sk_buff *{function}")
        end = source.find("\n}\n", start)
        if start < 0 or end < 0:
            sys.exit(f"cannot locate prepared {function}() in {relative}")
        body = source[start:end]
        for symbol in ("skb_gso_fraglist_ok(", "skb_cow_head(skb, 0)"):
            if symbol not in body:
                sys.exit(f"kernel 6.18.{sublevel} is missing {symbol} in {function}()")
        print(f"Linux 6.18.{sublevel}: upstream TCP fraglist implementation verified in {relative}")

    udp_sources = list(Path("build_dir").glob(
        "target-*/linux-*/linux-*/net/ipv4/udp_offload.c"
    ))
    if len(udp_sources) != 1 or "skb_gso_fraglist_ok(" not in udp_sources[0].read_text():
        sys.exit("Linux 6.18 stable UDP GSO path is missing skb_gso_fraglist_ok()")
    print(f"Linux 6.18.{sublevel}: upstream shared fraglist eligibility helper verified in UDP GSO.")
else:
    print(f"Linux 6.18.{sublevel}: TCP GSO backports 654-01/654-02 remain required and were not skipped.")
PY
python3 - <<'PY'
from pathlib import Path
import sys

candidates = list(Path("build_dir").glob("target-*/linux-*/linux-*/net/sched/sch_cake.c"))
if len(candidates) != 1:
    sys.exit(f"expected one prepared sch_cake.c, found {len(candidates)}")
source = candidates[0].read_text()
if "static bool cake_flow_active(" not in source:
    sys.exit("prepared sch_cake.c is missing PR #27039 730-03 active-flow lookup optimization")
if "gso_whole" in source or "cake_gso_dequeue_whole" in source or "cake_split_head(" in source:
    sys.exit("prepared sch_cake.c unexpectedly contains removed 730-03 whole-aggregate split lifecycle")
print("PR #27039 730-03 active-flow optimisation is present; dropped whole-GSO-aggregate lifecycle symbols are absent.")
PY
kernel_config_fragment="target/linux/qualcommbe/config-6.18"
for symbol in CONFIG_ARM64_ERRATUM_858921 CONFIG_ARM_ARCH_TIMER_OOL_WORKAROUND; do
  grep -Fxq "$symbol=y" "$kernel_config_fragment" || fail "Cortex-A73 workaround missing after target-kernel preparation: $symbol"
done
edma_patch_dir="target/linux/qualcommbe/patches-6.18"
[[ -f "$edma_patch_dir/0370-net-ethernet-qualcomm-edma-wake-the-Tx-queue-of-the-completed-ring.patch" ]] || fail "OpenWrt main EDMA 0370 prerequisite missing"
[[ -f "$edma_patch_dir/0371-net-ethernet-qualcomm-ppe-fix-freed-skb-reuse-in-rx-reaping.patch" ]] || fail "upstream OpenWrt 0371 PPE RX ownership fix missing"
[[ -f "$edma_patch_dir/9999-net-ethernet-qualcomm-edma-close-the-Tx-queue-stop-wake-races.patch" ]] || fail "local EDMA 9999 reserved-tail follow-up missing"
jidu_dts="target/linux/qualcommbe/dts/ipq9554-jiorouter-ax6000-jidu6j11.dtsi"
grep -Fq 'spi-rx-bus-width = <4>;' "$jidu_dts" || fail "JIDU6J11 QPIC RX quad width missing"
grep -Fq 'spi-tx-bus-width = <4>;' "$jidu_dts" || fail "JIDU6J11 QPIC TX quad width missing"
endstep

step "Apply ath11k/mac80211 patches without compiling the package"
# Package prepare applies the full upstream and custom Wi-Fi patch series.
make package/kernel/mac80211/prepare -j"${PREFLIGHT_JOBS}" V=s
mac80211_makefile="package/kernel/mac80211/Makefile"
grep -Fxq 'PKG_RELEASE:=23' "$mac80211_makefile" || fail "OpenWrt PR #27480 mac80211 PKG_RELEASE bump is missing"
mac80211_lazy_patch="package/kernel/mac80211/patches/ath11k/958-wifi-ath11k-allocate-rxdma-monitor-buffers-lazily.patch"
cmp -s "$ROOT/patches/ath11k/958-wifi-ath11k-allocate-rxdma-monitor-buffers-lazily.patch" "$mac80211_lazy_patch" || fail "prepared ath11k 958 does not exactly match the protected local patch"
endstep

step "Verify AdGuard Home and Tailscale feed sources"
adguard_makefile="package/feeds/packages/adguardhome/Makefile"
tailscale_makefile="package/feeds/packages/tailscale/Makefile"
tailscale_init="package/feeds/packages/tailscale/files/tailscale.init"
grep -Fxq 'PKG_VERSION:=1.0.2' "$adguard_makefile" || fail "AdGuard Home 1.0.2 backport missing"
grep -Fxq 'PKG_VERSION:=1.106.5' "$tailscale_makefile" || fail "Tailscale version changed from 1.106.4"
grep -Fxq 'PKG_RELEASE:=2' "$tailscale_makefile" || fail "Tailscale package release bump missing"
grep -Fq 'service_running || /usr/sbin/tailscaled --cleanup' "$tailscale_init" || fail "Tailscale upgrade cleanup guard missing"
grep -Fq 'procd_set_param file /usr/sbin/tailscaled' "$tailscale_init" || fail "Tailscale procd file watch missing"
grep -Fq 'service_stopped()' "$tailscale_init" || fail "Tailscale cleanup hook missing"
# Download only: verify source URLs and hashes without requiring build_dir host extractors.
make package/feeds/packages/adguardhome/download -j1 V=s
make package/feeds/packages/tailscale/download -j1 V=s
endstep

step "Verify merged iwinfo IPQ9574 device ID"
grep -Eq '^IWINFO_SOURCE_VERSION=[0-9a-f]{40}$' "$ROOT/build-info.env" || fail "iwinfo pinned source revision was not recorded"
grep -Fxq 'IWINFO_IPQ9574_DEVICE_ID_SOURCE=upstream' "$ROOT/build-info.env" || fail "merged iwinfo IPQ9574 device ID is not sourced upstream"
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
