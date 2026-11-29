#!/usr/bin/env bash
set -euo pipefail

SRC="${1:?usage: verify-ath11k-patches.sh <backports-source-dir>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

require_text() {
  local file="$1" needle="$2" description="$3"
  if ! grep -Fq -- "$needle" "$file"; then
    echo "::error::Ath11k preflight: missing $description in $file"
    exit 1
  fi
}

require_count() {
  local file="$1" needle="$2" expected="$3" description="$4"
  local actual
  actual="$(grep -Fc -- "$needle" "$file" || true)"
  if [ "$actual" -ne "$expected" ]; then
    echo "::error::Ath11k preflight: expected $expected occurrence(s) of $description in $file, found $actual"
    exit 1
  fi
}

require_define_value() {
  local file="$1" symbol="$2" expected="$3" description="$4"
  if ! grep -Eq "^[[:space:]]*#define[[:space:]]+${symbol}[[:space:]]+${expected}([[:space:]]|$)" "$file"; then
    echo "::error::Ath11k preflight: ${description} must be ${expected} in ${file}"
    exit 1
  fi
}

DP="$SRC/drivers/net/wireless/ath/ath11k/dp.c"
DPH="$SRC/drivers/net/wireless/ath/ath11k/dp.h"
DPTX="$SRC/drivers/net/wireless/ath/ath11k/dp_tx.c"
DPTXH="$SRC/drivers/net/wireless/ath/ath11k/dp_tx.h"
DPRX="$SRC/drivers/net/wireless/ath/ath11k/dp_rx.c"
CORE="$SRC/drivers/net/wireless/ath/ath11k/core.c"
COREH="$SRC/drivers/net/wireless/ath/ath11k/core.h"
MAC="$SRC/drivers/net/wireless/ath/ath11k/mac.c"
MACH="$SRC/drivers/net/wireless/ath/ath11k/mac.h"
MAC_TX="$SRC/net/mac80211/tx.c"
MAC_IH="$SRC/net/mac80211/ieee80211_i.h"
MAC_STATUS="$SRC/net/mac80211/status.c"
MAC_API_H="$SRC/include/net/mac80211.h"
MAC_API_RX="$SRC/net/mac80211/rx.c"
PCIC="$SRC/drivers/net/wireless/ath/ath11k/pcic.c"
AHB="$SRC/drivers/net/wireless/ath/ath11k/ahb.c"
WIPHY_SYSFS="$SRC/net/wireless/sysfs.c"

for file in "$DP" "$DPH" "$DPTX" "$DPTXH" "$DPRX" "$CORE" "$COREH" "$MAC" "$MACH" "$MAC_TX" "$MAC_IH" "$MAC_STATUS" "$PCIC" "$AHB" "$WIPHY_SYSFS"; do
  [ -s "$file" ] || { echo "::error::Ath11k preflight: missing patched source $file"; exit 1; }
done

# Linux 6.18.65 changed sysfs namespace callbacks to return ns_common.
# The local backports-7.2 compatibility patch must update both the callback
# prototype and the network-namespace conversion before wireless compilation.
# The upstream compatibility patch intentionally keeps the pre-6.18.65
# const-void callback inside the #else fallback. Its presence is not an error:
# on this 6.18.65 target the ns_common branch must be selected by the guard.
python3 - "$WIPHY_SYSFS" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
current = legacy = None

for i, line in enumerate(lines):
    if line.strip() != "#if LINUX_VERSION_IS_GEQ(6,18,65)":
        continue
    depth = 1
    else_index = None
    end_index = None
    for j in range(i + 1, len(lines)):
        directive = lines[j].strip()
        if directive.startswith("#if "):
            depth += 1
        elif directive == "#endif":
            depth -= 1
            if depth == 0:
                end_index = j
                break
        elif directive == "#else" and depth == 1:
            else_index = j
    if else_index is not None and end_index is not None and else_index < end_index:
        current = "\n".join(lines[i + 1:else_index])
        legacy = "\n".join(lines[else_index + 1:end_index])
        break

if current is None or legacy is None:
    print(f"::error::Ath11k preflight: expected 6.18.65 namespace compatibility #if/#else block in {path}")
    raise SystemExit(1)
if "static const struct ns_common *wiphy_namespace(const struct device *d)" not in current:
    print(f"::error::Ath11k preflight: 6.18.65 branch does not declare ns_common wiphy_namespace in {path}")
    raise SystemExit(1)
if "return to_ns_common(wiphy_net(wiphy));" not in current:
    print(f"::error::Ath11k preflight: 6.18.65 branch does not convert wiphy_net to ns_common in {path}")
    raise SystemExit(1)
if "static const void *wiphy_namespace(const struct device *d)" not in legacy:
    print(f"::error::Ath11k preflight: legacy const-void fallback is missing from #else in {path}")
    raise SystemExit(1)
if "return wiphy_net(wiphy);" not in legacy:
    print(f"::error::Ath11k preflight: legacy callback return is missing from #else in {path}")
    raise SystemExit(1)
print("::notice::Linux 6.18.65 selects ns_common; const-void callback is retained only for older kernels")
PY

# The RX TCP-GSO merge consumes a mac80211 API added by companion patch 516.
require_text "$MAC_API_H" "struct net_device *ieee80211_sta_rx_netdev(struct ieee80211_sta *sta);" "RX netdev API declaration"
require_text "$MAC_API_RX" "ieee80211_sta_rx_netdev(struct ieee80211_sta *pubsta)" "RX netdev API implementation"
require_text "$MAC_API_RX" "EXPORT_SYMBOL(ieee80211_sta_rx_netdev);" "RX netdev API export"

# The ath11k scheduler depends on the mac80211 TXQ scheduling-round fix
# carried by current OpenWrt main as subsystem patch 015.
require_text "$MAC_TX" "local->schedule_open[ac]" "mac80211 TXQ scheduling-round open flag"
require_text "$MAC_IH" "bool schedule_open[IEEE80211_NUM_ACS];" "mac80211 TXQ scheduling-round state"

# Encapsulation-offload frames need the mac80211 AQL station lookup fix.
require_text "$MAC_STATUS" "ieee80211_lookup_ra_sta(sdata, skb, &sta, false)" "AQL station lookup for freed 802.3 frames"

# Airtime queue limits and per-station TX/RX airtime accounting.
require_text "$MAC" "NL80211_EXT_FEATURE_AQL" "AQL feature advertisement"
require_text "$MAC" "NL80211_EXT_FEATURE_AIRTIME_FAIRNESS" "airtime-fairness feature advertisement"
require_text "$MAC" "ath11k_mac_schedule_txq" "driver TXQ scheduler"
require_text "$MAC" ".wake_tx_queue" "custom wake_tx_queue operation"
require_text "$DPRX" "ieee80211_sta_register_airtime(sta, airtime_tid, tx_duration, 0);" "TX airtime accounting call"
require_text "$DPRX" "max_t(u8, common->num_users, 1)" "per-user airtime division for OFDMA/MU-MIMO"
require_count "$DPRX" "u8 airtime_tid;" 1 "airtime_tid declaration"
require_count "$DPRX" "ieee80211_sta_register_airtime(sta, airtime_tid, tx_duration, 0);" 1 "TX airtime accounting call"
require_text "$DPRX" "ieee80211_sta_register_airtime(peer->sta, tid, 0," "RX airtime accounting call"

# #25982 exposes firmware PPDU retry counts through nl80211 station statistics.
require_text "$COREH" "u32 tx_retries;" "per-station TX retry counter"
require_text "$DPRX" "arsta->tx_retries +=" "HTT PPDU retry accumulation"
require_text "$MAC" "sinfo->tx_retries = arsta->tx_retries;" "station TX retry export"
require_text "$MAC" "NL80211_STA_INFO_TX_RETRIES" "station TX retry statistics flag"

python3 "$ROOT/scripts/verify-ath11k-source.py" "$DPRX"

# Keep the compatible 999z03 batch-free completion path. The optional
# 999z10 chunked-poll patch fails hunks 2 and 3 against this pinned backports
# 7.2 tree after 999z03; 999z12 depends on that unrebased chunk structure. The
# 999z11 ring-pointer patch also fails its dp_tx.c and mac.c hunks after the
# earlier TXQ patches; defer it rather than applying only its partial changes.
require_text "$DPTX" "struct ath11k_dp_tx_compl c = { .free = LIST_HEAD_INIT(c.free) };" "compatible batched completion free-list state"
require_text "$DPTX" "ath11k_dp_tx_complete_msdu(ar, msdu, &ts, &c);" "compatible batched completion callback"
for deferred_patch in \
  "$ROOT/patches/ath11k/999z10-ath11k-batch-tx-completion-poll.patch" \
  "$ROOT/patches/ath11k/999z12-ath11k-prefetch-tx-completion-buffers.patch" \
  "$ROOT/patches/ath11k/999z11-ath11k-cache-ring-pointers.patch"; do
  if [ -e "$deferred_patch" ]; then
    echo "::error::Deferred ath11k patch must be rebased against the active pinned backports/TXQ source before inclusion: $(basename "$deferred_patch")"
    exit 1
  fi
done
if grep -Fq "ATH11K_DP_TX_COMPL_CHUNK" "$DPTX"; then
  echo "::error::Unrebased chunked TX-completion implementation is present"
  exit 1
fi

# Completion-budget handling and completion-driven TXQ rescheduling.
require_text "$DP" "ath11k_dp_tx_completion_handler(ab, i, budget)" "budgeted TX completion call"
require_text "$DP" "tot_work_done += work_done;" "NAPI completion accounting"
require_text "$DPTX" "while (done < budget" "bounded TX completion loop"
require_text "$DPTX" "ath11k_mac_tx_push_pending" "completion-driven TXQ rescheduling"
require_text "$DPTXH" "int budget);" "budgeted completion declaration"
require_text "$MACH" "void ath11k_mac_tx_push_pending" "TXQ rescheduling prototype"

# TX/RX buffer lifecycle, page-pool allocation, IRQ idempotence and ring-size reduction.
require_text "$CORE" "ath11k_dp_tx_free_pending(ab);" "firmware-recovery TX skb cleanup"
require_text "$DPTX" "void ath11k_dp_tx_free_pending" "pending TX skb cleanup implementation"
require_text "$DPH" "struct page_pool *page_pool;" "dedicated RX page pool"
require_text "$DPRX" "page_pool_dev_alloc_frag" "RX page-pool fragment allocator"
require_text "$DPRX" "page_pool_create(&pp_params)" "per-radio RX page-pool creation"
require_text "$DPRX" "ath11k_dp_rx_buf_lookup_ent" "lazy RX buffer-entry lookup"
require_text "$DPRX" "ath11k_dp_rx_ent_skb" "lazy skb conversion for RX buffers"
require_text "$DPRX" "ath11k_dp_rx_buf_build" "RX skb construction from a page-pool buffer"

# 999z06 intentionally keeps an skb-pointer table for TX in struct dp_tx_ring.
# 999z20 changes only the RX ring table, so inspect that structure rather than
# globally rejecting the still-valid TX declaration in dp.h.
python3 - "$DPH" <<'PY'
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
source = path.read_text(encoding="utf-8", errors="replace")
match = re.search(r"(?ms)^\s*struct dp_rxdma_ring\s*\{(.*?)^\s*\};", source)
if not match:
    print(f"::error::Ath11k preflight: could not locate struct dp_rxdma_ring in {path}")
    raise SystemExit(1)

body = match.group(1)
if not re.search(r"(?m)^\s*void\s*\*\s*\*bufs\s*;", body):
    print(f"::error::Ath11k preflight: RX ring must use void **bufs after page-pool patch 9924 in {path}")
    raise SystemExit(1)
if re.search(r"(?m)^\s*struct\s+sk_buff\s*\*\s*\*bufs\s*;", body):
    print(f"::error::Ath11k preflight: obsolete skb-pointer RX buffer table remains in struct dp_rxdma_ring in {path}")
    raise SystemExit(1)

print("::notice::RX buffer table is void ** in struct dp_rxdma_ring; skb-pointer TX table remains permitted")
PY
require_text "$DPH" "u32 *free_ids;" "RX buffer free-ID stack"
require_text "$DPRX" "rx_ring->refill_deficit" "RX refill deficit retention"
require_text "$DPRX" "min_t(int, req_entries + rx_ring->refill_deficit" "retry of previously unallocated RX refill buffers"
require_text "$DPRX" "rx_ring->refill_deficit = num_remain;" "RX refill deficit update"
if grep -Fq "ath11k_rx_refill_early" "$DPRX"; then
  echo "::error::Ath11k preflight: obsolete intermediate refill flag survived patch 999z18"
  exit 1
fi
require_text "$DP" "ath11k_dp_service_rx_refill(ab, grp_id);" "RX refill service before budgeted handlers"
require_text "$DPRX" "ATH11K_DP_RX_REFILL_CHUNK" "batched RX refill IDs"
# Catch accidental double-diff-prefix additions that patch(1) would turn
# into literal '+' tokens in C source (previously caused dp_rx.c compilation failure).
if grep -Eq '^[[:space:]]*\+[[:space:]]*(return;|})[[:space:]]*$' "$DPRX"; then
  echo "::error::Ath11k preflight: literal '+' diff marker remains before return/brace in dp_rx.c"
  exit 1
fi
require_text "$DPRX" "skb_set_hash(msdu," "hardware RX flow hash propagation"
require_text "$DPRX" "static void ath11k_dp_rx_h_hash" "hardware RX flow-hash helper"
require_text "$DPRX" "rx_desc_get_flow_id_toeplitz" "hardware Toeplitz flow-hash descriptor accessor"
require_text "$SRC/drivers/net/wireless/ath/ath11k/hw.h" "rx_desc_get_flow_id_toeplitz" "hardware flow-hash hw_ops declaration"
require_text "$SRC/drivers/net/wireless/ath/ath11k/hw.c" "rx_desc_get_flow_id_toeplitz = ath11k_hw_ipq8074_rx_desc_get_flow_id_toeplitz" "IPQ9574/IPQ8074 flow-hash accessor wiring"
if grep -Eq "rx_hash_(set|zero)" "$COREH" "$SRC/drivers/net/wireless/ath/ath11k/debugfs.c"; then
  echo "::error::Ath11k preflight: unsupported optional RX hash debug counters must not be referenced"
  exit 1
fi
require_text "$DPRX" "RX_MSDU_START_INFO2_IP_FIXED_HDR_VALID" "RX checksum verification only after parsed IP header"
require_text "$DPRX" "FIELD_GET(RX_MSDU_DESC_INFO0_MSDU_LENGTH, info0)" "bounded RX page-pool DMA sync length"
require_text "$DPRX" "dp->reo_dst_cont[ring_id]" "RX continuation-chain DMA sync tracking"
require_text "$SRC/drivers/net/wireless/ath/ath11k/hal.c" "ath11k_hal_srng_dst_sync" "batched cached destination-ring DMA sync"
# The source-ring cached tail-pointer optimization belongs to the deferred
# 999z11 ring-pointer patch, whose dp_tx.c/mac.c hunks do not apply cleanly to
# this pinned backports-7.2 tree. Keep the destination-ring sync checks below;
# do not require an implementation that is deliberately not in this patch set.
require_text "$DPTX" "napi_consume_skb(msdu, budget);" "batched TX completion skb frees"
require_text "$MAC" "ath11k_mac_txq_work" "deferred TXQ bottom-half work"
require_text "$MAC" "set_bit(txq->ac, &ar->txq_woken);" "coalesced TXQ access-category recording"
require_text "$MAC" "queue_work(system_bh_wq, &ar->txq_work);" "bottom-half TXQ wake scheduling"
require_text "$MAC" "cancel_work_sync(&ar->txq_work);" "TXQ work teardown synchronization"
require_text "$COREH" "unsigned long txq_woken;" "pending TXQ access-category bitset"
require_text "$PCIC" "irq_set_affinity_and_hint" "PCI IRQ affinity placement"
require_text "$PCIC" "irq_update_affinity_hint" "PCI IRQ affinity cleanup"
require_text "$AHB" "ath11k_ahb_ext_grp_disable(irq_grp);" "idempotent AHB IRQ disable"
# Keep AHB DP-ring interrupts distributed while leaving copy-engine groups on their default CPU.
require_text "$AHB" "static int ath11k_ahb_ext_irq_cpu(struct ath11k_base *ab, int i)" "AHB DP-ring CPU mapper"
require_text "$AHB" "ab->hw_params.ring_mask->rx[i]" "AHB REO ring affinity lookup"
require_text "$AHB" "ab->hw_params.ring_mask->tx[i]" "AHB TX completion ring affinity lookup"
require_text "$AHB" "cpumask_nth((ffs(rx) - 1) % num_online_cpus()," "AHB RX ring CPU distribution"
require_text "$AHB" "cpumask_nth((ffs(tx) - 1) % num_online_cpus()," "AHB TX ring CPU distribution"
require_text "$AHB" "irq_set_affinity_and_hint(ab->irq_num[irq_grp->irqs[j]]," "AHB DP IRQ affinity hint"
require_text "$AHB" "irq_update_affinity_hint(ab->irq_num[irq_grp->irqs[j]], NULL);" "AHB DP IRQ affinity cleanup"
# Verify the intended 512 MiB-router RX memory profile exactly.
require_define_value "$DPH" DP_RXDMA_BUF_RING_SIZE 2048 "RXDMA buffer ring"
require_define_value "$DPH" DP_RXDMA_REFILL_RING_SIZE 2048 "RXDMA refill ring"
require_define_value "$DPH" DP_RXDMA_ERR_DST_RING_SIZE 1024 "RXDMA error destination ring"
require_define_value "$DPH" DP_RXDMA_MON_STATUS_RING_SIZE 256 "RX monitor status ring"
require_define_value "$DPH" DP_RXDMA_MONITOR_BUF_RING_SIZE 256 "RX monitor buffer ring"
require_define_value "$DPH" DP_RXDMA_MONITOR_DST_RING_SIZE 512 "RX monitor destination ring"
require_define_value "$DPH" DP_RXDMA_MONITOR_DESC_RING_SIZE 256 "RX monitor descriptor ring"

# The experimental IDR-capacity patch that failed compilation must stay absent.
if grep -Fq "ath11k_dp_tx_idr_remove" "$DPTX"; then
  echo "::error::Ath11k preflight: obsolete experimental IDR helper is present"
  exit 1
fi

echo "::notice::Ath11k preflight passed: AQL, TXQ scheduling, page-pool RX, RX/TX buffer tables, refill protection, batched TX frees, page-pool RX and IRQ affinity are present"
