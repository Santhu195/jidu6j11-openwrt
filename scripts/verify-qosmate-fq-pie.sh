#!/bin/sh
set -eu
[ "$#" -eq 3 ] || { echo "usage: verify-qosmate-fq-pie.sh BACKEND_DIR LUCI_DIR CONFIG_FILE" >&2; exit 2; }
BACKEND_DIR="$1"
LUCI_DIR="$2"
CONFIG_FILE="$3"

BACKEND="$BACKEND_DIR/etc/qosmate.sh"
BACKEND_MAKEFILE="$BACKEND_DIR/Makefile"
LUCI_JS="$LUCI_DIR/htdocs/luci-static/resources/view/hfsc.js"
LUCI_MAKEFILE="$LUCI_DIR/Makefile"

for file in "$BACKEND" "$BACKEND_MAKEFILE" "$LUCI_JS" "$LUCI_MAKEFILE" "$CONFIG_FILE"; do
    [ -s "$file" ] || { echo "ERROR: required FQ-PIE verification input missing: $file" >&2; exit 1; }
done

grep -Fq 'setup_fq_pie_qdisc()' "$BACKEND"
grep -Fq 'local PIE_TARGET=$((3 * CODEL_TARGET))' "$BACKEND"
grep -Fq 'tupdate 15ms' "$BACKEND"
grep -Fq 'memory_limit "$MEMORY_LIMIT"' "$BACKEND"
grep -Fq 'quantum "$((MTU * 2))"' "$BACKEND"
grep -Fq 'setup_fq_pie_qdisc "$DEV" "1:11" "$RATE" "$MTU" "$TARG" "10:"' "$BACKEND"
grep -Fq 'setup_fq_pie_qdisc "$DEV" "1:$i" "$RATE" "$MTU" "$TARG" ""' "$BACKEND"
grep -Fq 'fq_codel|fq_pie|netem' "$BACKEND"
grep -Fq 'cake|fq_codel|fq_pie)' "$BACKEND"

[ "$(grep -Fc "o.value('fq_pie', _('FQ-PIE'));" "$LUCI_JS")" -eq 2 ]
grep -Fq '+kmod-sched-fq-pie' "$BACKEND_MAKEFILE"
grep -Fq 'PKG_RELEASE:=2' "$BACKEND_MAKEFILE"
grep -Fq 'PKG_RELEASE:=3' "$LUCI_MAKEFILE"
grep -qx 'CONFIG_PACKAGE_kmod-sched-fq-pie=y' "$CONFIG_FILE"
grep -qx 'CONFIG_PACKAGE_kmod-sched-pie=y' "$CONFIG_FILE"

echo "QoSmate FQ-PIE backend, HFSC selectors, kernel modules and firmware config verified."
