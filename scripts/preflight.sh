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

# Source preparation can build a substantial set of OpenWrt host tools.
# Use available CPUs, but budget at least 3 GiB of available RAM per worker
# so the faster preflight does not turn into an out-of-memory failure.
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
    "ethtool-full", "iperf3", "jq", "kmod-wireguard", "wireguard-tools", "luci-proto-wireguard", "irtt", "fping", "mtr-nojson", "kmod-tcp-bbr", "kmod-sched",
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
    "QOSMATE_COMMIT": "be5c02e07b39765e62c486a942777c9a63e4ec5e",
    "QOSMATE_LUCI_COMMIT": "ae2a3cd8c62ef13079ac4d909dd4407ebcbc951d",
}
for key, revision in expected_qosmate_revisions.items():
    if pins[key] != revision:
        sys.exit(f"{key} must remain pinned to reviewed QoSmate v1.11.0 revision {revision}")

for directory in (root / "patches/openwrt", root / "patches/packages",
                  root / "patches/qosmate", root / "patches/ath11k", root / "patches/subsys",
                  root / "tree/target/linux/qualcommbe/patches-6.18",
                  root / "tree/target/linux/generic/backport-6.18",
                  root / "tree/target/linux/generic/hack-6.18",
                  root / "tree/target/linux/generic/pending-6.18",
                  root / "tree/package/network/services/hostapd/patches",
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
if any(name.startswith("0367-") for name in qc_names):
    sys.exit("local PPE RX skb-ownership patch duplicates OpenWrt main's upstream 0371 fix; keep the upstream patch only")
for prefix in ("0363", "0364", "0365", "9999"):
    matches = [name for name in qc_names if name.startswith(prefix)]
    if len(matches) != 1:
        sys.exit(f"expected exactly one Qualcomm patch with prefix {prefix}, found {matches}")
if any("do-not-reuse-a-freed-skb" in name for name in qc_names):
    sys.exit("obsolete 0366 is still present; PR #24191 must replace it")

ath11k_dir = root / "patches/ath11k"
expected_ath11k = {
    "957-wifi-ath11k-use-private-page-frag-caches-for-rxdma.patch",
    "958-wifi-ath11k-allocate-rxdma-monitor-buffers-lazily.patch",
    "959-wifi-ath11k-scale-dp-rings-on-low-memory-systems.patch",
    "9920-wifi-ath11k-pack-peer-cache-in-skb-rxcb.patch",
}
present_ath11k = {p.name for p in ath11k_dir.glob("*.patch")}
missing_ath11k = expected_ath11k - present_ath11k
if missing_ath11k:
    sys.exit("required ath11k gaming patches are missing: " +
             ", ".join(sorted(missing_ath11k)))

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
    "710-net-sched-sch_cake-configure-sync_time-via-debugfs.patch",
    "728-01-net-sched-sch_cake-count-the-arriving-packet-in-the-autorate-window.patch",
    "728-02-net-sched-sch_cake-charge-an-SCTP-GSO-packet-by-its-own-segments.patch",
    "730-00-net-sched-sch_cake-annotate-the-reads-of-the-shared-cake_mq-config.patch",
    "730-01-net-sched-sch_cake-give-the-shaper-timer-slack.patch",
    "730-02-net-sched-sch_cake-dither-the-flow-quantum-from-a-per-tin-generator.patch",
    "730-03-net-sched-sch_cake-skip-the-dissection-for-a-packet-of-an-active-flow.patch",
    "730-04-net-sched-sch_cake-share-the-cake_mq-rate-by-backlog-and-flow-weight.patch",
    "730-05-net-sched-sch_cake-form-the-nat-hash-of-a-plain-IPv4-packet-without-the-dissection.patch",
    "730-06-net-sched-sch_cake-answer-the-dequeue-after-an-enqueue-while-the-shaper-holds-back.patch",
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
    "719-v7.4-net-skbuff-don-t-BUG-on-bad-arguments-to-pskb_expand_head.patch",
}
gso_dir = root / "tree/target/linux/generic/backport-6.18"
present_gso = {p.name for p in gso_dir.glob("*.patch")} if gso_dir.exists() else set()
if present_gso != expected_gso:
    sys.exit(f"Generic backport overlay mismatch: expected {sorted(expected_gso)}, found {sorted(present_gso)}")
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
    "9695-wifi-ath11k-only-trust-the-RX-checksum-of-a-frame-the-hardware-checked.patch",
    "9696-wifi-ath11k-drop-decapped-frames-with-a-source-other-than-the-station.patch",
    "9697-wifi-ath11k-clear-the-crypto-flags-of-the-receive-status-for-each-MSDU.patch",
    "96971-wifi-ath11k-refill-the-RX-buffers-of-a-reap-that-completed-no-MSDU.patch",
    "96972-wifi-ath11k-check-the-pdev-id-of-an-RX-buffer-cookie.patch",
    "96973-wifi-ath11k-check-the-MAC-id-of-a-TX-completion.patch",
    "969751-wifi-ath11k-free-the-rest-of-an-MSDU-whose-length-ends-early.patch",
    "969752-wifi-ath11k-fix-the-DMA-direction-of-a-reinjected-RX-buffer.patch",
    "969753-wifi-ath11k-check-the-RX-error-codes-before-counting-them.patch",
    "969754-wifi-ath11k-copy-the-peer-address-for-the-RX-debug-message.patch",
    "969755-wifi-ath11k-drop-a-raw-MPDU-that-comes-in-several-MSDUs.patch",
    "969756-wifi-ath11k-set-up-the-monitor-reap-timer-on-every-target.patch",
    "982-wifi-ath11k-use-page_pool-for-the-RX-refill-ring.patch",
    "983-wifi-ath11k-replace-the-RX-buffer-IDR-with-a-table.patch",
    "9908-wifi-ath11k-set-the-skb-hash-of-a-received-frame-from-the-hardware.patch",
    "9916-wifi-ath11k-sync-a-cached-ring-s-new-entries-once-per-head-read.patch",
    "9917-wifi-ath11k-prefetch-the-buffers-of-the-REO-entries-ahead.patch",
    "9918-wifi-ath11k-look-the-peer-of-a-received-MSDU-up-once.patch",
    "9919-wifi-ath11k-take-the-refill-buffer-lock-without-a-second-BH-disable.patch",
    "9920-wifi-ath11k-pack-peer-cache-in-skb-rxcb.patch",
    "970-wifi-ath11k-use-queue-mapping-for-WCN6750-ring-selection.patch",
    "971-wifi-ath11k-remove-skb-parameter-from-get_ring_selector.patch",
    "972-wifi-ath11k-implement-custom-wake_tx_queue-with-flow-control.patch",
    "973-wifi-ath11k-free-tx-skbs-through-ieee80211_free_txsk.patch",
    "9731-wifi-ath11k-report-a-dropped-frame-with-its-station.patch",
    "974-wifi-ath11k-enable-airtime-queue-limits.patch",
    "975-wifi-ath11k-report-the-pending-tx-MSDU-count-in-soc_.patch",
    "976-wifi-ath11k-report-tx-airtime-and-enable-airtime-fai.patch",
    "977-wifi-ath11k-schedule-TXQs-from-the-driver.patch",
    "978-wifi-ath11k-run-the-TXQ-scheduler-on-tx-completion.patch",
    "979-wifi-ath11k-charge-received-airtime-to-the-station-d.patch",
    "980-wifi-ath11k-stop-a-scheduling-round-when-the-hardwar.patch",
    "981-wifi-ath11k-budget-the-tx-completion-handler.patch",
    "9811-wifi-ath11k-keep-a-lone-low-rate-PPDU-from-the-rate-given-to-mac80211.patch",
    "9812-wifi-ath11k-set-the-AQL-limits-of-a-station-from-its-PPDUs.patch",
    "984-wifi-ath11k-batch-TX-completion-frees-and-peer-lookups.patch",
    "956-wifi-ath11k-require-unique-station-addresses-per-radio.patch",
    "987-wifi-ath11k-replace-the-TX-buffer-IDR-with-a-table.patch",
    "9906-wifi-ath11k-keep-the-RX-refill-ring-from-running-dry.patch",
    "99091-wifi-ath11k-parse-each-TX-completion-into-a-cleared-status.patch",
    "9911-wifi-ath11k-read-the-device-ring-pointers-only-when-they-are-needed.patch",
    "9928-wifi-ath11k-spread-the-DP-ring-interrupts-of-an-AHB-device-over-the-CPUs.patch",
    "9521-wifi-ath11k-apply-the-160-MHz-NSS-ratio-to-the-radio.patch",
    "9561-wifi-ath11k-initialise-the-CE-descriptor-waitqueue-once-per-device.patch",
    "986-wifi-ath11k-push-TXQs-from-BH-work.patch",
    "9904-wifi-ath11k-request-only-the-PPDU-stats-TLVs-it-reads.patch",
    "9923-wifi-ath11k-wake-a-TXQ-without-an-atomic-when-its-push-is-pending.patch",
    "9871-wifi-ath11k-fill-the-TCL-ring-once-per-dequeue-run.patch",
    "99061-wifi-ath11k-route-control-frames-to-their-own-RX-ring.patch",
    "99201-wifi-ath11k-hand-the-CPU-only-the-part-of-a-REO-buffer-the-device-wrote.patch",
    "9922-wifi-ath11k-give-the-refill-buffers-their-ids-a-chunk-at-a-time.patch",
    "99707-wifi-ath11k-print-the-age-of-the-oldest-queued-frame-per-TID.patch",
    "99805-wifi-ath11k-keep-voice-and-video-going-while-throttled.patch",
    "968-wifi-ath11k-keep-the-cooling-device-across-a-firmware-recovery.patch",
    "9681-wifi-ath11k-send-the-throttle-state-when-a-radio-starts.patch",
    "9692-wifi-ath11k-replace-a-pairwise-key-in-place.patch",
    "9693-wifi-ath11k-forget-a-key-the-firmware-failed-to-remove.patch",
    "9694-wifi-ath11k-do-not-fail-a-station-state-change-down-the-list.patch",
    "969711-wifi-ath11k-decide-for-each-REO-exception-entry-whether-it-is-dropped.patch",
    "969712-wifi-ath11k-return-the-link-descriptor-of-a-dropped-RX-fragment.patch",
    "9682-wifi-ath11k-register-all-cooling-devices-without-HWMON.patch",
    "96976-wifi-ath11k-reconnect-the-stations-of-an-AP-after-a-restart.patch",
}
ath11k_dir = root / "patches/ath11k"
missing_ath11k = sorted(name for name in required_ath11k if not (ath11k_dir / name).is_file())
if missing_ath11k:
    sys.exit("required ath11k patches missing: " + ", ".join(missing_ath11k))

# Patch 980 changes the TX-IDR admission helper to use the selected ring profile.
# Patch 981 must carry that exact prototype as context when it changes the TX
# completion handler to a budgeted, integer-returning API. Catch stale series
# context here, before cloning/preparing the full OpenWrt tree.
ring_profile_patch = (ath11k_dir / "980-wifi-ath11k-stop-a-scheduling-round-when-the-hardwar.patch").read_text()
completion_budget_patch = (ath11k_dir / "981-wifi-ath11k-budget-the-tx-completion-handler.patch").read_text()
profile_prototype = (
    "+bool ath11k_dp_tx_idr_has_room(struct ath11k_base *ab,\n"
    "+\t\t\t\t       struct dp_tx_ring *tx_ring);"
)
if profile_prototype not in ring_profile_patch:
    sys.exit("ath11k patch 980 does not define the profile-aware TX-IDR helper prototype")
profile_context = profile_prototype.replace("+", " ", 1).replace("\n+", "\n ", 1)
if profile_context not in completion_budget_patch:
    sys.exit("ath11k patch 981 has stale dp_tx.h context; expected the profile-aware TX-IDR helper prototype")
if "bool ath11k_dp_tx_idr_has_room(struct dp_tx_ring *tx_ring);" in completion_budget_patch:
    sys.exit("ath11k patch 981 still expects the obsolete one-argument TX-IDR helper")

subsys_dir = root / "patches/subsys"
required_subsys = {
    "9000-wifi-mac80211-keep-the-16-MB-TXQ-memory-limit-for-HE-radios.patch",
    "9001-wifi-mac80211-let-a-driver-set-the-AQL-limits-of-a-station.patch",
    "9002-wifi-mac80211-compute-the-airtime-estimate-in-64-bits.patch",
    "9003-wifi-mac80211-use-the-ampdu-argument-of-ieee80211_calc_expected_tx_airtime.patch",
    "9004-wifi-mac80211-clamp-the-AQL-airtime-estimate-before-narrowing-it.patch",
    "9005-wifi-mac80211-need-the-band-only-for-a-legacy-rate-in-the-AQL-estimate.patch",
}
missing_subsys = sorted(name for name in required_subsys if not (subsys_dir / name).is_file())
if missing_subsys:
    sys.exit("required mac80211 AQL patches missing: " + ", ".join(missing_subsys))
if (subsys_dir / "519-wifi-mac80211-count-the-airtime-AQL-charges-and-refunds.patch").exists():
    sys.exit("always-on AQL charge/refund audit counters are excluded from the latency path")

# PR #27480 installs its own copy of the lazy-monitor patch. The local
# prepare overlay must replace only that exact upstream blob with the
# RX-buffer-table-compatible 958 patch; reject any unreviewed replacement.
prepare_script = (root / "scripts/prepare.sh").read_text()
for token in (
    '"$relative_path" == "958-wifi-ath11k-allocate-rxdma-monitor-buffers-lazily.patch"',
    '881d1a4a5c78c165d3ee1d699a0671364a64fd6e',
    'Rebased exact upstream PR #27480 ath11k 958 patch',
    'copy_overlay_tree "$ROOT/patches/subsys" package/kernel/mac80211/patches/subsys "mac80211-subsys"',
    'PKG_RELEASE:=26',
    'echo "CONFIG_TOOLCHAINOPTS=y" >> .config',
    'echo "# CONFIG_GDB is not set" >> .config',
    'Compile-only validation: target GDB disabled',
    "grep -Fxq \'CONFIG_TOOLCHAINOPTS=y\' .config",
    "grep -Fxq \'# CONFIG_GDB is not set\' .config",
):
    if token not in prepare_script:
        sys.exit("prepare.sh is missing the guarded PR #27480 ath11k 958 replacement: " + token)

# The 61 imported files comprise the RX correctness/performance chain,
# unique-STA check (956), 160 MHz NSS ratio (9521), CE waitqueue init (9561),
# cooling device recovery, start throttle state & non-HWMON multi-radio registration (968/9681/9682),
# PTK rekey & STA state fixes (9692/9693/9694),
# REO exception drop & RX fragment link-desc return (969711/969712),
# AP client reconnect after firmware restart (96976),
# TX charge cleanup, station-aware drop accounting, flow-control,
# AQL/TXQ scheduling, BH TXQ push (986/9923), batched TCL ring fill (9871),
# batch peer lookup/free, TX buffer table (987), PPDU stats TLV filter (9904),
# control-frame RX ring (99061), RX refill ring guard & chunk IDs (9906/9922),
# partial REO DMA sync (99201), cleared TX status (99091), lazy ring reads (9911),
# AHB DP-ring IRQ spreading (9928), oldest-queued-frame age (99707),
# and thermal VO/VI protection (99805).
# are validated with the router's existing ath11k patch set.
local_ath11k = {
    "957-wifi-ath11k-use-private-page-frag-caches-for-rxdma.patch",
    "958-wifi-ath11k-allocate-rxdma-monitor-buffers-lazily.patch",
    "959-wifi-ath11k-present-fixed-merged-regulatory-domain.patch",
    "959-wifi-ath11k-scale-dp-rings-on-low-memory-systems.patch",
    "96974-wifi-ath11k-free-the-IRQs-requested-before-a-failure-in-PCI-IRQ-setup.patch",
    "96975-wifi-ath11k-spread-the-DP-ring-interrupts-over-the-CPUs.patch",
    "9920-wifi-ath11k-pack-peer-cache-in-skb-rxcb.patch",
}
imported_ath11k = required_ath11k - local_ath11k
if len(imported_ath11k) != 61:
    sys.exit(f"expected exactly 61 imported ath11k RX/TX/AQL patches, found {len(imported_ath11k)}")
for patch_name in sorted(imported_ath11k):
    patch_data = (ath11k_dir / patch_name).read_bytes()
    if bytes([13]) in patch_data:
        sys.exit(f"imported ath11k patch has CRLF line endings: {patch_name}")
    patch_header = patch_data.split(bytes([10]), 1)[0]
    mboxrd_patches = {
        "970-wifi-ath11k-use-queue-mapping-for-WCN6750-ring-selection.patch",
        "971-wifi-ath11k-remove-skb-parameter-from-get_ring_selector.patch",
        "972-wifi-ath11k-implement-custom-wake_tx_queue-with-flow-control.patch",
    }
    if patch_name in mboxrd_patches:
        if patch_header != b"From mboxrd@z Thu Jan  1 00:00:00 1970":
            sys.exit(f"ath11k mailbox header changed unexpectedly: {patch_name}")
    elif not re.fullmatch(rb"From [0-9a-f]{40} Mon Sep 17 00:00:00 2001", patch_header):
        sys.exit(f"imported ath11k patch is missing a valid git-format-patch header: {patch_name}")
    if bytes([10]) + b"Subject: [PATCH" not in patch_data:
        sys.exit(f"imported ath11k patch is missing its [PATCH] subject: {patch_name}")

# Reject malformed unified diffs before the expensive source download/prepare.
def validate_unified_patch(patch):
    lines = patch.read_text().splitlines()
    hunks = 0
    i = 0
    while i < len(lines):
        match = re.match(r"^@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@", lines[i])
        if not match:
            i += 1
            continue
        hunks += 1
        old_expected = int(match.group(1) or 1)
        new_expected = int(match.group(2) or 1)
        old_seen = new_seen = 0
        j = i + 1
        while j < len(lines):
            line = lines[j]
            if line.startswith(("@@ ", "--- a/", "diff --git ")) or line == "-- ":
                break
            if line == "":
                sys.exit(f"unprefixed blank line in unified hunk: {patch}:{j + 1}")
            if line.startswith("\\"):
                j += 1
                continue
            if line[0] == " ":
                old_seen += 1
                new_seen += 1
            elif line[0] == "-":
                old_seen += 1
            elif line[0] == "+":
                new_seen += 1
            else:
                sys.exit(f"invalid unified-diff line prefix in {patch}:{j + 1}")
            j += 1
        if (old_seen, new_seen) != (old_expected, new_expected):
            sys.exit(
                f"unified hunk count mismatch in {patch}:{i + 1}: "
                f"expected {old_expected}/{new_expected}, got {old_seen}/{new_seen}"
            )
        i = j
    if hunks == 0:
        sys.exit(f"patch contains no unified-diff hunks: {patch}")

for patch in sorted(ath11k_dir.glob("*.patch")):
    validate_unified_patch(patch)
for patch in sorted(subsys_dir.glob("*.patch")):
    validate_unified_patch(patch)

page_pool_patch = (ath11k_dir /
    "982-wifi-ath11k-use-page_pool-for-the-RX-refill-ring.patch").read_text()
if "\tstruct page_frag_cache frag_cache;" not in page_pool_patch:
    sys.exit("ath11k 982 no longer carries the local per-ring page-fragment cache context")
if "ath11k_dp_rx_alloc_skb(rx_ring" not in page_pool_patch or "skb_reserve(skb" not in page_pool_patch:
    sys.exit("ath11k 982 must retain the local page-fragment allocator as the non-page-pool fallback")
refill_hunk = page_pool_patch.split("@@ -371", 1)[-1].split("@@ ", 1)[0]
if ("+" + "\t\t\tskb = dev_alloc_skb(") in refill_hunk or ("+" + "\t\t\t\tskb_pull(") in refill_hunk:
    sys.exit("ath11k 982 reintroduced the incompatible upstream allocator instead of the local fallback")

# The imported page-pool teardown must be rebased after the earlier local
# 957 patch, which introduces the private page-fragment cache drain.
pool_free_hunk_match = re.search(
    r"^@@ [^\n]*ath11k_dp_rxdma_buf_ring_free[^\n]*\n(.*?)(?=^@@ [^\n]*ath11k_dp_rxdma_ring_buf_setu|\Z)",
    page_pool_patch, re.M | re.S
)
if not pool_free_hunk_match:
    sys.exit("ath11k 982 page-pool teardown hunk is missing")
pool_free_hunk = pool_free_hunk_match.group(1)
cache_drain = re.search(
    r"^ \tpage_frag_cache_drain\(&rx_ring->frag_cache\);$",
    pool_free_hunk, re.M
)
pool_guard = re.search(r"^\+\s*if \(rx_ring->page_pool\) \{$", pool_free_hunk, re.M)
pool_destroy = re.search(r"^\+\s*page_pool_destroy\(rx_ring->page_pool\);$", pool_free_hunk, re.M)
if not cache_drain or not pool_guard or not pool_destroy:
    sys.exit("ath11k 982 must preserve local cache drain and page-pool release in the ring-free hunk")
if not (cache_drain.start() < pool_guard.start() < pool_destroy.start()):
    sys.exit("ath11k 982 must drain private page-fragment cache before destroying the page pool")

buffer_table_patch = (ath11k_dir /
    "983-wifi-ath11k-replace-the-RX-buffer-IDR-with-a-table.patch").read_text()
if "\tstruct page_frag_cache frag_cache;" not in buffer_table_patch:
    sys.exit("ath11k 983 drops the local per-ring page-fragment cache field")
# Validate the RX-buffer table as a bounded, reversible ID allocator. The
# teardown hunk must retain the page-fragment cache drain before destroying
# the page pool; allow the diff's context marker and tab indentation.
table_invariants = {
    "ring-sized ID table": r"^\+\s*u32 num = rx_ring->bufs_max \* 2 \+ 1;",
    "reserved ID zero": r"^\+\s*for \(id = num; id-- > 1;\)",
    "buffer slot assignment": r"^\+\s*rx_ring->bufs\[id\] = skb;",
    "bounded lookup": r"^\+\s*if \(unlikely\(id >= rx_ring->num_ids\)\)",
    "empty free-ID guard": r"^\+\s*if \(unlikely\(!rx_ring->num_free\)\)",
    "bounded return guard": r"^\+\s*if \(unlikely\(id >= rx_ring->num_ids \|\| !rx_ring->bufs\[id\]\)\)",
}
for label, pattern in table_invariants.items():
    if not re.search(pattern, buffer_table_patch, re.M):
        sys.exit(f"ath11k 983 is missing its {label} invariant")

if re.search(r"^\+.*\bidr_(?:alloc|find|remove|destroy|init)\s*\(", buffer_table_patch, re.M):
    sys.exit("ath11k 983 reintroduces IDR operations in the RX-buffer table conversion")

for token in (
    "kvfree(rx_ring->bufs);",
    "kvfree(rx_ring->free_ids);",
    "struct sk_buff **bufs;",
    "u32 *free_ids;",
    "bufs = rx_ring->bufs;",
    "free_ids = rx_ring->free_ids;",
    "rx_ring->bufs = NULL;",
    "rx_ring->free_ids = NULL;",
    "rx_ring->num_ids = 0;",
    "rx_ring->num_free = 0;",
    "kvfree(bufs);",
    "kvfree(free_ids);",
):
    if token not in buffer_table_patch:
        sys.exit(f"ath11k 983 does not release/reset RX-buffer table state: {token}")

teardown_match = re.search(
    r"^@@ -520,2 \+587,9 @@ static int ath11k_dp_rxdma_buf_ring_free\n(.*?)(?=^@@ |\Z)",
    buffer_table_patch, re.M | re.S
)
if not teardown_match:
    sys.exit("ath11k 983 has no isolated RX-buffer-table teardown hunk")
teardown_hunk = teardown_match.group(1)
for token in (
    "+\tbufs = rx_ring->bufs;",
    "+\tfree_ids = rx_ring->free_ids;",
    "+\trx_ring->bufs = NULL;",
    "+\trx_ring->free_ids = NULL;",
    "+\trx_ring->num_ids = 0;",
    "+\trx_ring->num_free = 0;",
    "+\tspin_unlock_bh(&rx_ring->bufs_lock);",
    "+\tkvfree(bufs);",
    "+\tkvfree(free_ids);",
):
    if token not in teardown_hunk:
        sys.exit(f"ath11k 983 isolated teardown hunk is missing: {token}")
added_teardown_lines = "\n".join(line[1:] for line in teardown_hunk.splitlines() if line.startswith("+"))
if re.search(r"\bidr_(?:destroy|remove|find|alloc)\s*\(", added_teardown_lines) or "idr_lock" in added_teardown_lines:
    sys.exit("ath11k 983 teardown hunk must not add obsolete IDR operations/lock")
unlock_pos = added_teardown_lines.find("spin_unlock_bh(&rx_ring->bufs_lock);")
free_pos = added_teardown_lines.find("kvfree(bufs);")
free_ids_pos = added_teardown_lines.find("kvfree(free_ids);")
if min(unlock_pos, free_pos, free_ids_pos) < 0 or not (unlock_pos < free_pos < free_ids_pos):
    sys.exit("ath11k 983 must release bufs_lock before freeing either kvmalloc-backed array")

release_patch = root / "patches/openwrt/0005-mac80211-bump-release-for-ath11k-rx-cpu-port.patch"
if release_patch.exists():
    sys.exit("remove the stale-index mac80211 release patch; prepare.sh now applies a guarded 23 -> 24 bump")

lazy_monitor_patch = (ath11k_dir / "958-wifi-ath11k-allocate-rxdma-monitor-buffers-lazily.patch").read_text()
if "ATH11K_FLAG_MONITOR_STARTED" in lazy_monitor_patch:
    sys.exit("ath11k 958 is stale: the pdev-time MONITOR_STARTED condition must be removed")
if "-\tif (ar->ab->hw_params.rxdma1_enable) {" not in lazy_monitor_patch:
    sys.exit("ath11k 958 must remove eager RXDMA monitor-buffer setup from pdev initialization")
if "ath11k_dp_rxdma_mon_buf_ring_setup" not in lazy_monitor_patch:
    sys.exit("ath11k 958 lazy monitor-ring setup entry point is missing")

for token in (
    "+\tspin_lock_bh(&rx_ring->bufs_lock);",
    "+\tempty = !rx_ring->bufs || !rx_ring->num_ids ||",
    "+\t\trx_ring->num_free == rx_ring->num_ids - 1;",
):
    if lazy_monitor_patch.count(token) != 2:
        sys.exit("ath11k 958 must check RX-buffer-table emptiness before and after lazy setup: " + token)
added_lazy_monitor_lines = "\n".join(
    line[1:] for line in lazy_monitor_patch.splitlines() if line.startswith("+")
)
if "idr_lock" in added_lazy_monitor_lines or "idr_is_empty(" in added_lazy_monitor_lines:
    sys.exit("ath11k 958 reintroduces IDR state removed by the RX-buffer-table conversion")

rc_local = (root / "files/etc/rc.local").read_text()
if any(token in rc_local for token in ("txcmpl_", "DP_EXT_IRQ", "rps_cpus", "xps_cpus")):
    sys.exit("rc.local must not override driver-owned EDMA/ath11k IRQ or RPS/XPS affinity")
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

required_package_patches = {
    "0001-tailscale-bump-1.106.8.patch",
    "0002-tailscale-upgrade-cleanup.patch",
    "0003-tailscale-go-memory-controls.patch",
    "0004-miniupnpd-bump-2.3.14.patch",
    "0005-fping-bump-5.6.patch",
    "0006-mtr-bump-0.97.patch",
}
package_patch_dir = root / "patches/packages"
missing_package_patches = sorted(name for name in required_package_patches if not (package_patch_dir / name).is_file())
if missing_package_patches:
    sys.exit("required package backports missing: " + ", ".join(missing_package_patches))

print("QoSmate 495/390 and all four CS4 rules validated.")
print("EDMA/ath11k/package changes and queue-steering ownership staged.")
print("Exact live-router Tailscale IPv6 files are required before firmware build.")
print("Local patches have mail headers and LF line endings.")
print("Upstream PPE RX ownership fix, local EDMA TX race follow-up, and single CAKE-MQ 707 profile verified.")
PY
endstep

step "Prepare exact OpenWrt source, apply local patches and resolve feeds"
bash scripts/prepare.sh

step "Verify guarded mac80211 package release"
mac80211_makefile="$ROOT/openwrt/package/kernel/mac80211/Makefile"
[[ -f "$mac80211_makefile" ]] || fail "prepared mac80211 Makefile is missing"
[[ "$(grep -c '^PKG_RELEASE:=' "$mac80211_makefile")" == "1" ]] || fail "prepared mac80211 Makefile must contain exactly one PKG_RELEASE field"
grep -Fxq 'PKG_RELEASE:=26' "$mac80211_makefile" || fail "prepared mac80211 release must be 26 after the ath11k TX/AQL overlay"
endstep

step "Verify QoSmate v1.11.0 native APK packaging metadata"
qosmate_backend="$ROOT/openwrt/package/qosmate"
qosmate_frontend="$ROOT/openwrt/package/luci-app-qosmate"
qosmate_fixups="$qosmate_backend/file_fixups.txt"
qosmate_init="$qosmate_backend/etc/init.d/qosmate"
qosmate_autorate_init="$qosmate_backend/etc/init.d/qosmate-autorate"
qosmate_pkg_defaults="$qosmate_backend/etc/uci-defaults/90-qosmate-package"
qosmate_makefile="$qosmate_backend/Makefile"
qosmate_acl="$qosmate_frontend/root/usr/share/rpcd/acl.d/luci-app-qosmate.json"

[[ -f "$qosmate_fixups" ]] || fail "QoSmate v1.11.0 file_fixups.txt is missing"
[[ -s "$qosmate_pkg_defaults" ]] || fail "QoSmate v1.11.0 90-qosmate-package uci-defaults script is missing"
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
  [[ -s "$qosmate_backend/$source_file" ]] || fail "QoSmate v1.11.0 source file missing: $source_file"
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

# v1.11.0 builds natively as UPD_CHANNEL="package" (self-updater disabled).
grep -Fq 'UPD_CHANNEL="package"' "$qosmate_makefile" || fail "QoSmate v1.11.0 Makefile does not set UPD_CHANNEL=package"
grep -Fq '+coreutils-sleep' "$qosmate_makefile" || fail "QoSmate runtime dependency +coreutils-sleep is missing"
grep -Fq './etc/init.d/qosmate ./etc/init.d/qosmate-autorate $(1)/etc/init.d/' "$qosmate_makefile" || fail "QoSmate autorate init service is not packaged"
grep -Fq './etc/qosmate.sh ./etc/qosmate-autorate.sh $(1)/usr/lib/qosmate/' "$qosmate_makefile" || fail "QoSmate autorate daemon is not packaged under /usr/lib/qosmate"
grep -Fq './etc/qosmate-autorate-tc.sh' "$qosmate_makefile" || fail "QoSmate autorate TC helper is not packaged"
grep -Fq '90-qosmate-package' "$qosmate_makefile" || fail "QoSmate package uci-defaults script is not packaged"

[[ -f "$qosmate_acl" ]] || fail "QoSmate v1.11.0 LuCI ACL is missing"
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
  for pkg in adguardhome tailscale qosmate luci-app-qosmate etherwake kmod-fs-ksmbd kmod-batman-adv batctl-default miniupnpd-nftables luci-app-upnp kmod-nat46 kmod-nf-conntrack-netlink kmod-nft-compat kmod-ip6tables kmod-ipt-ipset kmod-ipt-core kmod-ipt-conntrack-extra kmod-ipt-ipopt ethtool-full iperf3 jq kmod-wireguard wireguard-tools luci-proto-wireguard irtt fping mtr-nojson kmod-tcp-bbr kmod-sched kmod-sched-core kmod-sched-cake kmod-ifb; do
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
if "vars->rec_inv_sqrt = inv_sqrt_cache[0];" not in source:
    sys.exit("prepared sch_cake.c is missing COBALT v2 rec_inv_sqrt initialization (patch 735)")
if "cobalt_control(now,\n\t\t\t\t\t\t\t p->interval,\n\t\t\t\t\t\t\t vars->rec_inv_sqrt);\n\t\t\tschedule = ktime_sub(now, vars->drop_next);" not in source:
    sys.exit("prepared sch_cake.c is missing COBALT v2 schedule recomputation (patch 735)")
print("PR #27039 730-03 active-flow optimisation and COBALT v2 premature-drop fix (735) verified.")
PY
kernel_config_fragment="target/linux/qualcommbe/config-6.18"
for symbol in CONFIG_ARM64_ERRATUM_858921 CONFIG_ARM_ARCH_TIMER_OOL_WORKAROUND; do
  grep -Fxq "$symbol=y" "$kernel_config_fragment" || fail "Cortex-A73 workaround missing after target-kernel preparation: $symbol"
done
edma_patch_dir="target/linux/qualcommbe/patches-6.18"
[[ -f "$edma_patch_dir/0370-net-ethernet-qualcomm-edma-wake-the-Tx-queue-of-the-completed-ring.patch" ]] || fail "OpenWrt main EDMA 0370 prerequisite missing"
[[ -f "$edma_patch_dir/0371-net-ethernet-qualcomm-ppe-fix-freed-skb-reuse-in-rx-reaping.patch" ]] || fail "OpenWrt main PPE RX skb-ownership fix missing"
[[ -f "$edma_patch_dir/0372-net-ethernet-qualcomm-edma-spread-Tx-completion-ring-interrupts-over-cores.patch" ]] || fail "upstream OpenWrt 0372 EDMA Tx completion IRQ affinity fix missing"
[[ -f "$edma_patch_dir/9999-net-ethernet-qualcomm-edma-close-the-Tx-queue-stop-wake-races.patch" ]] || fail "local EDMA 9999 reserved-tail follow-up missing"
[[ -f "$edma_patch_dir/0366-net-ethernet-qualcomm-ppe-prevent-tx-error-counter-underflow.patch" ]] || fail "upstream PPE TX-counter underflow fix missing"
jidu_dts="target/linux/qualcommbe/dts/ipq9554-jiorouter-ax6000-jidu6j11.dtsi"
grep -Fq 'spi-rx-bus-width = <4>;' "$jidu_dts" || fail "JIDU6J11 QPIC RX quad width missing"
grep -Fq 'spi-tx-bus-width = <4>;' "$jidu_dts" || fail "JIDU6J11 QPIC TX quad width missing"
endstep

step "Apply ath11k/mac80211 patches and verify the prepared RX datapath"
# Package prepare applies the full upstream and custom Wi-Fi patch series.
if ! make package/kernel/mac80211/prepare -j"${PREFLIGHT_JOBS}" V=s; then
  echo "=== ath11k patch reject files ==="
  while IFS= read -r reject; do
    echo "--- $reject"
    sed -n '1,220p' "$reject"
  done < <(find build_dir -type f -path '*/drivers/net/wireless/ath/ath11k/*.rej' -print)
  python3 - <<'PY'
from pathlib import Path

sources = list(Path("build_dir").glob(
    "target-*/linux-*/mac80211-regular/backports-*/drivers/net/wireless/ath/ath11k/dp_rx.c"
))
for source in sources:
    lines = source.read_text().splitlines()
    start = next((i for i, line in enumerate(lines)
                  if "static int ath11k_dp_rxdma_buf_ring_free" in line), None)
    if start is None:
        continue
    print(f"=== prepared dp_rx.c teardown context: {source} ===")
    for number in range(max(0, start - 4), min(len(lines), start + 85)):
        print(f"{number + 1}: {lines[number]!r}")

tx_sources = list(Path("build_dir").glob(
    "target-*/linux-*/mac80211-regular/backports-*/drivers/net/wireless/ath/ath11k/dp_tx.c"
))
for source in tx_sources:
    lines = source.read_text().splitlines()
    start = next((i for i, line in enumerate(lines)
                  if "ath11k_dp_tx_completion_handler" in line), None)
    if start is None:
        continue
    print(f"=== prepared dp_tx.c completion handler context: {source} ===")
    for number in range(start, min(len(lines), start + 125)):
        print(f"{number + 1}: {lines[number]!r}")

headers = list(Path("build_dir").glob(
    "target-*/linux-*/mac80211-regular/backports-*/drivers/net/wireless/ath/ath11k/core.h"
))
for header in headers:
    lines = header.read_text().splitlines()
    start = next((i for i, line in enumerate(lines)
                  if "struct ath11k_skb_rxcb" in line), None)
    if start is None:
        continue
    end = next((i for i in range(start + 1, len(lines)) if lines[i].strip() == "};"),
               min(len(lines), start + 70))
    print(f"=== prepared ath11k_skb_rxcb in core.h: {header} ===")
    for number in range(start, min(len(lines), end + 1)):
        print(f"{number + 1}: {lines[number]!r}")
PY
  fail "mac80211/ath11k patch preparation failed; reject and source context printed above"
fi
mac80211_makefile="package/kernel/mac80211/Makefile"
grep -Fxq 'PKG_RELEASE:=26' "$mac80211_makefile" || fail "mac80211 CPU/RX port release bump is missing (expected 26)"
python3 - <<'PY'
from pathlib import Path
import re
import sys

source_patches = Path("../patches/ath11k")
prepared_patches = Path("package/kernel/mac80211/patches/ath11k")
if not source_patches.is_dir() or not prepared_patches.is_dir():
    sys.exit("ath11k patch source or prepared patch directory is missing")
for patch in sorted(source_patches.glob("*.patch")):
    prepared = prepared_patches / patch.name
    if not prepared.is_file() or patch.read_bytes() != prepared.read_bytes():
        sys.exit(f"prepared ath11k patch differs from repository source: {patch.name}")

source_subsys = Path("../patches/subsys")
prepared_subsys = Path("package/kernel/mac80211/patches/subsys")
if not source_subsys.is_dir() or not prepared_subsys.is_dir():
    sys.exit("mac80211 subsystem patch source or prepared directory is missing")
for patch in sorted(source_subsys.glob("*.patch")):
    prepared = prepared_subsys / patch.name
    if not prepared.is_file() or patch.read_bytes() != prepared.read_bytes():
        sys.exit(f"prepared mac80211 subsystem patch differs from repository source: {patch.name}")

rx_sources = list(Path("build_dir").glob(
    "target-*/linux-*/mac80211-regular/backports-*/drivers/net/wireless/ath/ath11k/dp_rx.c"
))
if len(rx_sources) != 1:
    sys.exit(f"expected one prepared ath11k dp_rx.c, found {len(rx_sources)}")
rx_source_path = rx_sources[0]
rx_source = rx_source_path.read_text()
rx_header = (rx_source_path.parent / "dp.h").read_text()
core_header = (rx_source_path.parent / "core.h").read_text()
rxcb_match = re.search(r"struct ath11k_skb_rxcb\s*\{(.*?)\n\};", core_header, re.S)
if not rxcb_match:
    sys.exit("prepared ath11k core.h has no ath11k_skb_rxcb structure")
rxcb_body = rxcb_match.group(1)
for field in ("struct ieee80211_sta *sta;", "bool sta_valid;"):
    if rxcb_body.count(field) != 1:
        sys.exit(f"prepared ath11k_skb_rxcb must contain exactly one {field}")
if "eth_native" in rxcb_body:
    sys.exit("prepared ath11k_skb_rxcb unexpectedly contains eth_native; pinned backports 7.2 layout differs")
# The station-cache addition must not push this control block beyond skb->cb.
rxcb_layout = (
    "dma_addr_t paddr;",
    "struct hal_rx_desc *rx_desc;",
    "struct ieee80211_sta *sta;",
    "u16 peer_id;",
    "u16 seq_no;",
    "bool is_first_msdu;",
    "bool is_last_msdu;",
    "bool is_continuation;",
    "bool is_mcbc;",
    "bool is_eapol;",
    "u8 err_rel_src;",
    "u8 err_code;",
    "u8 mac_id;",
    "u8 unmapped;",
    "u8 is_frag;",
    "u8 tid;",
    "bool sta_valid;",
)
if any(rxcb_body.count(field) != 1 for field in rxcb_layout):
    sys.exit("prepared ath11k_skb_rxcb fields are missing or duplicated after the packing patch")
rxcb_positions = [rxcb_body.index(field) for field in rxcb_layout]
if rxcb_positions != sorted(rxcb_positions):
    sys.exit("prepared ath11k_skb_rxcb is not packed in pointer/word/byte-field order")
for assignment in ("rxcb->sta = peer ? peer->sta : NULL;",
                   "rxcb->sta_valid = true;",
                   "rxcb->sta_valid = false;"):
    if assignment not in rx_source:
        sys.exit(f"prepared ath11k RX peer-cache path is missing: {assignment}")
rx_ring = re.search(r"struct dp_rxdma_ring\s*\{(.*?)\n\};", rx_header, re.S)
if not rx_ring:
    sys.exit("prepared ath11k dp.h has no dp_rxdma_ring definition")
monitor_setup_match = re.search(
    r"int ath11k_dp_rxdma_mon_buf_ring_setup\([^)]*\)\s*\{(.*?)\n\}",
    rx_source, re.S
)
if not monitor_setup_match:
    sys.exit("prepared ath11k source is missing the lazy RXDMA monitor-ring setup helper")
monitor_setup_body = monitor_setup_match.group(1)
for token in (
    "spin_lock_bh(&rx_ring->bufs_lock);",
    "!rx_ring->bufs || !rx_ring->num_ids ||",
    "rx_ring->num_free == rx_ring->num_ids - 1;",
):
    if monitor_setup_body.count(token) != 2:
        sys.exit("prepared lazy monitor setup is not fully rebased onto the RX-buffer table: " + token)
if "idr_lock" in monitor_setup_body or "idr_is_empty(" in monitor_setup_body:
    sys.exit("prepared lazy monitor setup still references removed IDR state")
for field in ("struct page_frag_cache frag_cache;", "struct page_pool *page_pool;"):
    if field not in rx_ring.group(1):
        sys.exit(f"prepared dp_rxdma_ring is missing preserved RX allocator field: {field}")

for symbol in (
    "page_pool_dev_alloc_frag", "ath11k_dp_rx_buf_get_id",
    "ath11k_dp_rx_alloc_skb", "ath11k_dp_rx_buf_is_pp",
    "page_frag_cache_drain", "page_pool_destroy",
):
    if symbol not in rx_source:
        sys.exit(f"prepared ath11k RX source is missing expected hybrid allocator/table symbol: {symbol}")

# Verify the new TX flow-control/AQL series is present in the prepared kernel sources.
driver_dir = rx_source_path.parent
mac_source = (driver_dir / "mac.c").read_text()
dp_tx_source = (driver_dir / "dp_tx.c").read_text()
core_source = (driver_dir / "core.c").read_text()
dp_header = (driver_dir / "dp.h").read_text()
for token, source in (
    ("ath11k_mac_op_wake_tx_queue", mac_source),
    ("ieee80211_next_txq", mac_source),
    ("ieee80211_txq_schedule_start", mac_source),
    ("ath11k_mac_tx_push_pending", mac_source),
    ("NL80211_EXT_FEATURE_AQL", mac_source),
    ("NL80211_EXT_FEATURE_AIRTIME_FAIRNESS", mac_source),
    ("ieee80211_sta_register_airtime", rx_source),
    ("charge_per_air", core_header),
    ("txq_lock[IEEE80211_NUM_ACS]", core_header),
    ("wake_tx_lock", dp_header),
    ("ath11k_dp_tx_idr_has_room", dp_tx_source),
    ("ath11k_dp_tx_buf_get_id", dp_tx_source),
    ("ath11k_dp_tx_buf_put_id", dp_tx_source),
    ("ath11k_dp_tx_free_pending", dp_tx_source),
    ("ath11k_dp_tx_drop", dp_tx_source),
    ("ath11k_dp_tx_drop_queued", dp_tx_source),
    ("ath11k_dp_tx_free_pending(ab)", core_source),
    ("ieee80211_free_txskb", dp_tx_source),
    ("sta_addr", dp_tx_source),
    ("ATH11K_SKB_STA", core_header),
    ("struct ath11k_dp_tx_compl", dp_tx_source),
    ("status.free_list = &c->free", dp_tx_source),
    ("napi_consume_skb(msdu, budget)", dp_tx_source),
    ("while (done < budget &&", dp_tx_source),
    ("done++;", dp_tx_source),
    ("return done;", dp_tx_source),
):
    if token not in source:
        sys.exit(f"prepared ath11k TX/AQL source is missing expected symbol: {token}")

# The low-memory ath11k ring profile removes DP_TX_IDR_SIZE and makes the
# completion ring length runtime-selected. Catch mismatches before compilation.
if "DP_TX_IDR_SIZE" in dp_tx_source or "DP_TX_IDR_SIZE" in dp_header:
    sys.exit("prepared ath11k TX path still references removed DP_TX_IDR_SIZE")
if "ath11k_dp_tx_bufs_init(struct ath11k_base *ab," not in dp_tx_source:
    sys.exit("ath11k TX buffer table initializer is missing")
if "ab->dp.profile->tx_comp_ring_size - 1" not in dp_tx_source:
    sys.exit("ath11k TX buffer table does not use the selected completion-ring profile")
if "bool ath11k_dp_tx_idr_has_room(struct ath11k_base *ab," not in dp_tx_source:
    sys.exit("ath11k TX admission check signature mismatch")
if "return data_race(tx_ring->num_free) != 0;" not in dp_tx_source:
    sys.exit("ath11k TX admission check does not read the free-ID count")
if "#define ATH11K_TX_COMPL_NEXT(ab, x)" not in dp_header:
    sys.exit("prepared ath11k completion macro signature differs from expected (ab, x) API")
if "ATH11K_TX_COMPL_NEXT(ab, tx_ring->tx_status_tail)" not in dp_tx_source:
    sys.exit("ath11k TX completion budget loop omits the required base-pointer macro argument")
if "ath11k_dp_tx_idr_has_room(ar->ab, tx_ring)" not in mac_source:
    sys.exit("ath11k TXQ scheduler does not pass the base pointer to the IDR capacity check")

mac80211_sources = list(Path("build_dir").glob(
    "target-*/linux-*/mac80211-regular/backports-*/net/mac80211/tx.c"
))
if len(mac80211_sources) != 1:
    sys.exit(f"expected one prepared mac80211 tx.c, found {len(mac80211_sources)}")
mac80211_dir = mac80211_sources[0].parent
mac_tx = mac80211_sources[0].read_text()
mac_sta = (mac80211_dir / "sta_info.c").read_text()
mac_airtime = (mac80211_dir / "airtime.c").read_text()
for token, source in (
    ("ieee80211_sta_set_aql_limits", mac_sta),
    ("mul_u32_u32", mac_airtime),
    ("band = NUM_NL80211_BANDS", mac_airtime),
):
    if token not in source:
        sys.exit(f"prepared mac80211 AQL source is missing expected symbol: {token}")


free_match = re.search(
    r"static int ath11k_dp_rxdma_buf_ring_free\([^;]*?\n\{(.*?)\n\}",
    rx_source, re.S
)
if not free_match:
    sys.exit("prepared ath11k dp_rx.c is missing the RX-buffer-ring teardown function")
free_body = free_match.group(1)
for symbol in (
    "struct sk_buff **bufs;",
    "u32 *free_ids;",
    "spin_lock_bh(&rx_ring->bufs_lock);",
    "bufs = rx_ring->bufs;",
    "free_ids = rx_ring->free_ids;",
    "rx_ring->bufs = NULL;",
    "rx_ring->free_ids = NULL;",
    "rx_ring->num_ids = 0;",
    "rx_ring->num_free = 0;",
    "spin_unlock_bh(&rx_ring->bufs_lock);",
    "kvfree(bufs);",
    "kvfree(free_ids);",
    "page_frag_cache_drain(&rx_ring->frag_cache);",
    "page_pool_destroy(rx_ring->page_pool);",
):
    if symbol not in free_body:
        sys.exit(f"prepared RX teardown is missing lifecycle step: {symbol}")
if re.search(r"\bidr_(?:destroy|remove|find|alloc)\s*\(", free_body) or "idr_lock" in free_body:
    sys.exit("prepared RX teardown still contains obsolete IDR operations/lock")
ordered_steps = [
    free_body.index("bufs = rx_ring->bufs;"),
    free_body.index("free_ids = rx_ring->free_ids;"),
    free_body.index("rx_ring->bufs = NULL;"),
    free_body.index("rx_ring->free_ids = NULL;"),
    free_body.index("spin_unlock_bh(&rx_ring->bufs_lock);"),
    free_body.index("kvfree(bufs);"),
    free_body.index("kvfree(free_ids);"),
    free_body.index("page_frag_cache_drain(&rx_ring->frag_cache);"),
    free_body.index("page_pool_destroy(rx_ring->page_pool);"),
]
if ordered_steps != sorted(ordered_steps):
    sys.exit("prepared RX teardown must detach under lock, free after unlock, drain fragments, then destroy page pool")
print("Prepared RX-ring teardown verified: detach/reset under lock, kvfree after unlock, fragment drain, then page-pool destroy.")

rejects = list(rx_source_path.parent.glob("*.rej"))
if rejects:
    sys.exit("ath11k patch preparation left reject files: " +
             ", ".join(path.name for path in rejects))
print("All repository ath11k and mac80211 subsystem patches are present byte-for-byte in the prepared mac80211 tree.")
print("Hybrid RX datapath verified: page-pool refill, local page-fragment fallback/drain, and bounded RX-buffer ID table.")
PY
for module_pkg in kmod-ath11k kmod-ath11k-pci kmod-ath11k-ahb; do
  grep -Eq "^CONFIG_PACKAGE_${module_pkg}=(m|y)$" .config || fail "JIDU profiles did not select required ath11k module package: ${module_pkg}"
done
endstep

step "Verify AdGuard Home, Tailscale, miniupnpd, fping and mtr feed sources"
adguard_makefile="package/feeds/packages/adguardhome/Makefile"
tailscale_makefile="package/feeds/packages/tailscale/Makefile"
tailscale_init="package/feeds/packages/tailscale/files/tailscale.init"
miniupnpd_makefile="package/feeds/packages/miniupnpd/Makefile"
fping_makefile="package/feeds/packages/fping/Makefile"
mtr_makefile="package/feeds/packages/mtr/Makefile"
grep -Fxq 'PKG_VERSION:=1.0.3' "$adguard_makefile" || fail "AdGuard Home 1.0.3 missing in packages feed"
grep -Fxq 'PKG_VERSION:=1.106.8' "$tailscale_makefile" || fail "Tailscale version changed from 1.106.8"
grep -Fxq 'PKG_RELEASE:=2' "$tailscale_makefile" || fail "Tailscale package release bump missing"
grep -Fq 'service_running || /usr/sbin/tailscaled --cleanup' "$tailscale_init" || fail "Tailscale upgrade cleanup guard missing"
grep -Fq 'procd_set_param file /usr/sbin/tailscaled' "$tailscale_init" || fail "Tailscale procd file watch missing"
grep -Fq 'service_stopped()' "$tailscale_init" || fail "Tailscale cleanup hook missing"
grep -Fq 'GOMEMLIMIT="$gomemlimit"' "$tailscale_init" || fail "Tailscale Go memory controls missing"
grep -Fxq 'PKG_VERSION:=2.3.14' "$miniupnpd_makefile" || fail "miniupnpd version changed from 2.3.14"
grep -Fxq 'PKG_VERSION:=5.6' "$fping_makefile" || fail "fping version changed from 5.6"
grep -Fxq 'PKG_VERSION:=0.97' "$mtr_makefile" || fail "mtr version changed from 0.97"
python3 - "$mtr_makefile" <<'PY'
import sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
inc_pos = text.find("include $(INCLUDE_DIR)/package.mk")
nw_pos = text.find("--without-ncursesw")
br_pos = text.find("--disable-braille")
if inc_pos < 0 or nw_pos < inc_pos or br_pos < inc_pos:
    sys.exit("mtr CONFIGURE_ARGS (--without-ncursesw / --disable-braille) must appear after include $(INCLUDE_DIR)/package.mk")
PY
# Download only: verify source URLs and hashes without requiring build_dir host extractors.
make package/feeds/packages/adguardhome/download -j1 V=s
make package/feeds/packages/tailscale/download -j1 V=s
make package/feeds/packages/miniupnpd/download -j1 V=s
make package/feeds/packages/fping/download -j1 V=s
make package/feeds/packages/mtr/download -j1 V=s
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
echo "PRE-FLIGHT PASSED: source/feed preparation, kernel and ath11k patch application, selected RX/TX/AQL dependency stack, package resolution, device profiles and protected Wi-Fi files. Module compilation, when requested, runs as a separate workflow step."
endstep
