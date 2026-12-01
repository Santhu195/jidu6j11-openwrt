#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="$ROOT/scripts/protected-wifi.sha1"
[ -f "$MANIFEST" ] || { echo "::error::Protected Wi-Fi manifest missing"; exit 1; }
failed=0
while read -r expected path; do
  [[ -z "${expected:-}" || "$expected" == \#* ]] && continue
  if [[ ! -f "$ROOT/$path" ]]; then
    echo "::error::Protected Wi-Fi file missing: $path"
    failed=1
    continue
  fi
  actual="$(git -C "$ROOT" hash-object "$path")"
  if [[ "$actual" != "$expected" ]]; then
    echo "::error::Protected Wi-Fi/BDF file changed: $path (expected $expected, got $actual)"
    failed=1
  else
    echo "Protected file unchanged: $path"
  fi
done < "$MANIFEST"
exit "$failed"
