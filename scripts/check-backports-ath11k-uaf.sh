#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OPENWRT="$ROOT/openwrt"
MAKEFILE="$OPENWRT/package/kernel/mac80211/Makefile"
PATCH_DIR="$OPENWRT/package/kernel/mac80211/patches/ath11k"
ARCHIVE="$OPENWRT/dl/backports-${version:-7.2}.tar.zst"
SOURCE_PATCH="$ROOT/experiments/stability/24658-ath11k-dp-rx-msdu-coalesce-uaf.patch"
DEST_PATCH="$PATCH_DIR/957-wifi-ath11k-fix-use-after-free-in-dp_rx_msdu_coalesce.patch"

version="$(sed -n 's/^PKG_SOURCE_VERSION:=//p' "$MAKEFILE" | head -n1)"
release="$(sed -n 's/^PKG_RELEASE:=//p' "$MAKEFILE" | head -n1)"
source_hash="$(sed -n 's/^PKG_HASH:=//p' "$MAKEFILE" | head -n1)"

# PKG_RELEASE is a packaging revision, not the identity of the downloaded
# backports source. It may change for unrelated dependency/packaging fixes.
# Pin the actual source version and archive hash. Check the cached archive
# itself too, so a stale or corrupt download cannot pass the source guard.
expected_source_hash="6ec76a4cb0988b5382b2fc5053610a56ada90b8ef6a5a4f2807cd433badb9454"
if [ "$version" != "7.2" ] || [ "$source_hash" != "$expected_source_hash" ]; then
  echo "::error::mac80211 backports source changed (version=$version release=$release hash=${source_hash:-missing}); re-audit PR #24658"
  exit 1
fi
if [ ! -s "$ARCHIVE" ]; then
  echo "::error::Pinned source archive missing: $ARCHIVE"
  exit 1
fi
archive_hash="$(sha256sum "$ARCHIVE" | awk '{print $1}')"
if [ "$archive_hash" != "$source_hash" ]; then
  echo "::error::Cached mac80211 archive hash mismatch (expected=$source_hash actual=$archive_hash)"
  exit 1
fi
for patch in \
  954-wifi-ath11k-make-external-IRQ-control-idempotent.patch \
  955-wifi-ath11k-use-private-page-frag-caches-for-rxdma.patch; do
  if [ ! -s "$PATCH_DIR/$patch" ]; then
    echo "::error::Required custom ath11k patch is missing: $patch"
    exit 1
  fi
done

member="$(tar --zstd -tf "$ARCHIVE" | grep -E '(^|/)drivers/net/wireless/ath/ath11k/dp_rx\.c$' | head -n1 || true)"
if [ -z "$member" ]; then
  echo "::error::ath11k/dp_rx.c not found inside the exact backports-7.2 archive"
  exit 1
fi

temporary="$(mktemp)"
trap 'rm -f "$temporary"' EXIT
tar --zstd -xOf "$ARCHIVE" "$member" > "$temporary"

status="$(python3 - "$temporary" <<'PY'
import re, sys
from pathlib import Path

source = Path(sys.argv[1]).read_text(errors="replace")
match = re.search(
    r"static\s+int\s+ath11k_dp_rx_msdu_coalesce\s*\(", source
)
if not match:
    raise SystemExit("ERROR: coalesce function definition not found in pinned source")

start = match.start()
brace = source.find("{", match.end())
if brace < 0:
    raise SystemExit("ERROR: function opening brace not found")
depth = 0
end = None
for pos in range(brace, len(source)):
    if source[pos] == "{":
        depth += 1
    elif source[pos] == "}":
        depth -= 1
        if depth == 0:
            end = pos + 1
            break
if end is None:
    raise SystemExit("ERROR: could not delimit coalesce function")

function = source[start:end]

# There are two dequeue loops: the first frees queued buffers on an
# allocation-error path; the second performs the coalescing copy and is the
# loop relevant to CVE/UAF #24658. Anchor on rem_len to avoid classifying the
# cleanup loop and falsely concluding the normal loop still dereferences RXCB.
anchor = function.find("rem_len = msdu_len - buf_first_len;")
if anchor < 0:
    raise SystemExit("ERROR: coalesce rem_len anchor missing; manual review required")
loop = function.find("while ((skb = __skb_dequeue(msdu_list))", anchor)
if loop < 0:
    raise SystemExit("ERROR: normal coalesce loop shape changed; manual review required")
free = function.find("dev_kfree_skb_any(skb);", loop)
if free < 0:
    raise SystemExit("ERROR: skb free site not found in normal coalesce loop")

before_free = function[loop:free]
after_free = function[free:]
cached_before_free = bool(re.search(
    r"\bis_continuation\s*=\s*rxcb->is_continuation\s*;", before_free
))
cached_value_used_after = bool(re.search(
    r"if\s*\(\s*!is_continuation\s*\)", after_free
))
stale_control_block_read_after = "rxcb->is_continuation" in after_free

if cached_before_free and cached_value_used_after and not stale_control_block_read_after:
    print("FIXED")
elif not cached_before_free and stale_control_block_read_after:
    print("MISSING")
else:
    raise SystemExit("ERROR: unfamiliar continuation/free pattern; refusing to guess")
PY
)"

if [ "$status" = "FIXED" ]; then
  echo "PR #24658 UAF fix already exists in exact backports 7.2 source; no extra patch and no package-version bump."
  exit 0
fi
if [ "$status" != "MISSING" ]; then
  echo "::error::Could not establish PR #24658 state"
  exit 1
fi
if [ -e "$DEST_PATCH" ]; then
  if cmp -s "$SOURCE_PATCH" "$DEST_PATCH"; then
    echo "Conditional PR #24658 UAF patch already staged at ath11k/957."
    exit 0
  fi
  echo "::error::Different ath11k/957 patch already exists; refusing overwrite"
  exit 1
fi
if [ ! -s "$SOURCE_PATCH" ]; then
  echo "::error::Saved isolated PR #24658 patch is missing: $SOURCE_PATCH"
  exit 1
fi

cp -p "$SOURCE_PATCH" "$DEST_PATCH"
echo "PR #24658 UAF fix missing in 7.2: staged only the UAF patch as ath11k/957."
echo "Full 954/955/957/959 order is validated by mac80211 package prepare."
