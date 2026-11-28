# JIDU6611 regulatory and BDF-selection diagnostics

## Scope

This branch adds diagnostic logging only. It does not change the country code,
regulatory rules, DFS region, BDF matching, firmware fallback order, or
non-PASS handling. It must not be used as a reason to bypass a firmware
regulatory rejection.

The router was observed operating normally on country IN with the integrated
radio on channel 1 and the QCN9074 on channel 36. The DFS/channel-120 errors
were historical messages from a previous channel-start attempt.

## JIDU6611 board-data identity

The JIDU6611 device tree requests the exact calibration variant
`JIDU6611` for both radio nodes:

- AHB/IPQ9574 2.4 GHz: `qcom,ath11k-calibration-variant = "JIDU6611"`
- PCIe/QCN9074 5 GHz: `qcom,ath11k-calibration-variant = "JIDU6611"`

The two BDF containers already present in `bdf/` are byte-for-byte identical
to the files in [firmware_qca-wireless PR #193](https://github.com/openwrt/firmware_qca-wireless/pull/193):

| Container | Repository blob | PR #193 blob |
|---|---|---|
| IPQ9574/AHB | `1b49fa135f63ecd6dbf9db54dfacddd7e71fad4a` | same |
| QCN9074/PCI | `25bc7b87944b89da0f7ae4855c943e211cba0e76` | same |

PR #193 contains six board variants per container: JIDU6111, JIDU6411,
JIDU6611, JIDU6711, JIDU6811 and JIDU6911. Its published decoder output
identifies the JIDU6611 variant without an `m` suffix. The PR discussion also
records the following JIDU6611 payload hashes from factory `0:BDF` partitions:

- IPQ9574: `ac7e638c1ce72e35d9853cf2eac5d424`
- QCN9074: `79965a8f921c9c8544dbf6deeb48632f`

A raw byte/string search can misleadingly display an `m` after a variant:
the ath11k board-container encoder uses byte `0x6d` (ASCII `m`) as its
padding byte. That padding is outside the board-name IE length and is not part
of the selected calibration identifier. Use the official `ath11k-bdencoder
--info` parser, not `strings` or an unbounded byte search, to identify the
actual names.

The preflight now runs the official decoder against both BDF files, checks
the six exact bus-specific variant identifiers, and verifies the reported
JIDU6611 payload hashes. This validates the containers' content, but does not
prove which entry the running router selected.

## Runtime selection logging

The new `989-wifi-ath11k-log-regulatory-and-bdf-selection.patch` logs:

1. The country-regulatory WMI event status, alpha2, DFS region, domain code,
   country numeric code, PHY ID/bitmap, and 2.4/5 GHz rule counts.
2. The primary board-2 lookup name.
3. The exact matched board name, firmware file path and payload length when
   API2 (`board-2.bin`) finds a match.
4. The result and payload length of the legacy API1 (`board.bin`) fallback.

The driver can try the primary variant name, a fallback name, a chip-ID-only
name, and finally the legacy `board.bin` API. An operational radio alone does
not prove that the primary `JIDU6611` entry was selected. The logs distinguish
these paths.

The regulatory log is intentionally observational. The existing non-PASS
status check and error return remain unchanged.

## Preflight failure corrected

The 2026-11-28 source-preflight run
[46179589773](https://github.com/Santhu195/jidu6j11-openwrt/actions/runs/46179589773)
stopped in the ath11k source validator, not in C compilation or an image build.
It rejected any occurrence of `struct sk_buff **bufs;` anywhere in
`dp.h`, even though the obsolete pointer member must only be absent from
`struct dp_rxdma_ring`. The check now scopes the assertion to that structure
and explicitly requires its `void **bufs;` member.

No kernel/image compilation, router module replacement, sysupgrade, or
regulatory bypass is part of this change.
