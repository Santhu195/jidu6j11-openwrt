#!/usr/bin/env python3
"""Add optional FQ-PIE selectors to pinned QoSmate v1.9.0 backend and LuCI."""
from pathlib import Path
import sys


def replace_exact(path: Path, old: bytes, new: bytes, count: int, label: str) -> None:
    data = path.read_bytes()
    actual = data.count(old)
    if actual != count:
        raise SystemExit(f"{label}: expected {count} match(es) in {path}, found {actual}")
    path.write_bytes(data.replace(old, new))


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit("usage: apply-qosmate-fq-pie.py QOSMATE_DIR LUCI_APP_DIR")

    backend = Path(sys.argv[1])
    luci = Path(sys.argv[2])
    backend_makefile = backend / "Makefile"
    backend_script = backend / "etc/qosmate.sh"
    luci_makefile = luci / "Makefile"
    hfsc_js = luci / "htdocs/luci-static/resources/view/hfsc.js"

    for path in (backend_makefile, backend_script, luci_makefile, hfsc_js):
        if not path.is_file():
            raise SystemExit(f"required pinned QoSmate source is missing: {path}")

    replace_exact(backend_makefile, b"PKG_RELEASE:=1", b"PKG_RELEASE:=2", 1,
                  "backend package release")
    replace_exact(
        backend_makefile,
        b"  DEPENDS:=+kmod-sched +ip-full +kmod-veth +tc-full +kmod-netem +kmod-sched-ctinfo +kmod-ifb +kmod-sched-cake +kmod-sched-red",
        b"  DEPENDS:=+kmod-sched +ip-full +kmod-veth +tc-full +kmod-netem +kmod-sched-ctinfo +kmod-ifb +kmod-sched-cake +kmod-sched-red +kmod-sched-fq-pie",
        1,
        "FQ-PIE kernel module dependency",
    )

    # Use 3x QoSmate's FQ-CoDel target. PIE's update interval is separate:
    # keep it at 15ms. Leave ECN at the kernel default (disabled).
    helper = b"""# Add FQ-PIE using three times QoSmate's calculated FQ-CoDel target.
# PIE's probability-update interval is independent of target and stays 15 ms.
setup_fq_pie_qdisc() {
    local DEV="$1" PARENT="$2" RATE="$3" MTU="$4" CODEL_TARGET="$5" HANDLE="$6"
    local PIE_TARGET=$((3 * CODEL_TARGET))
    local MEMORY_LIMIT=$((RATE * 200 / 8))
    [ "$MEMORY_LIMIT" -lt "$((MTU * 10))" ] && MEMORY_LIMIT=$((MTU * 10))

    if [ -n "$HANDLE" ]; then
        tc qdisc add dev "$DEV" parent "$PARENT" handle "$HANDLE" fq_pie \\
            target "$PIE_TARGET"ms tupdate 15ms \\
            memory_limit "$MEMORY_LIMIT" quantum "$((MTU * 2))"
    else
        tc qdisc add dev "$DEV" parent "$PARENT" fq_pie \\
            target "$PIE_TARGET"ms tupdate 15ms \\
            memory_limit "$MEMORY_LIMIT" quantum "$((MTU * 2))"
    fi
}

"""
    comment = b"# Function to setup the specific game qdisc (pfifo, red, fq_codel, netem, etc.)"
    data = backend_script.read_bytes()
    if data.count(comment) != 1:
        raise SystemExit("FQ-PIE helper insertion point changed in pinned QoSmate backend")
    backend_script.write_bytes(data.replace(comment, helper + comment, 1))
    replace_exact(
        backend_script,
        comment,
        b"# Function to setup the specific game qdisc (pfifo, red, fq_codel, fq_pie, netem, etc.)",
        1,
        "game qdisc function comment",
    )

    netem_case = b'''        "netem")'''
    pie_game_case = b'''        "fq_pie")
            setup_fq_pie_qdisc "$DEV" "1:11" "$RATE" "$MTU" "$TARG" "10:"
        ;;
        "netem")'''
    replace_exact(backend_script, netem_case, pie_game_case, 1, "gaming-class FQ-PIE case")

    unsupported = b'''        else
            print_msg -err "Unsupported qdisc for non-game traffic: $nongameqdisc"'''
    pie_non_game_case = b'''        elif [ "$nongameqdisc" = "fq_pie" ]; then
            setup_fq_pie_qdisc "$DEV" "1:$i" "$RATE" "$MTU" "$TARG" ""
        else
            print_msg -err "Unsupported qdisc for non-game traffic: $nongameqdisc"'''
    replace_exact(backend_script, unsupported, pie_non_game_case, 1, "non-game-class FQ-PIE case")

    replace_exact(
        backend_script,
        b"drr|qfq|pfifo|bfifo|red|fq_codel|netem) ;; # Supported qdiscs",
        b"drr|qfq|pfifo|bfifo|red|fq_codel|fq_pie|netem) ;; # Supported qdiscs",
        1,
        "gaming qdisc validation",
    )

    main_marker = b"# Main logic for selecting and applying the QoS system"
    validation = b'''# Validate non-game qdisc choice (used by HFSC).
if [ "$ROOT_QDISC" = "hfsc" ]; then
    case "$nongameqdisc" in
        cake|fq_codel|fq_pie) ;;
        *)
            print_msg -warn "Unsupported nongameqdisc '$nongameqdisc' selected in config. Reverting to 'fq_codel'."
            nongameqdisc="fq_codel"
            ;;
    esac
fi

'''
    data = backend_script.read_bytes()
    if data.count(main_marker) != 1:
        raise SystemExit("FQ-PIE non-game validation insertion point changed in pinned backend")
    backend_script.write_bytes(data.replace(main_marker, validation + main_marker, 1))

    data = hfsc_js.read_bytes()
    newline = b"\r\n" if b"\r\n" in data else b"\n"
    codel_option = b"        o.value('fq_codel', _('FQ_CODEL'));" + newline
    pie_option = codel_option + b"        o.value('fq_pie', _('FQ-PIE'));" + newline
    actual = data.count(codel_option)
    if actual != 2:
        raise SystemExit(f"HFSC LuCI selectors: expected 2 FQ-CoDel entries, found {actual}")
    hfsc_js.write_bytes(data.replace(codel_option, pie_option))

    # prepare.sh has already bumped LuCI to release 2 for its stats RPC fix.
    replace_exact(luci_makefile, b"PKG_RELEASE:=2", b"PKG_RELEASE:=3", 1,
                  "LuCI package release")
    print("Applied optional FQ-PIE support to pinned QoSmate v1.9.0 sources.")


if __name__ == "__main__":
    main()
