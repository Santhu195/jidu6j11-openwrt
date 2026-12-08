# Generic 6.18 fraglist GSO correctness fixes

Source: OpenWrt PR #27039, head `ed4c31047200e6ffa766efa5c0eb3d5043af5c2b`.

Imported as generic kernel correctness fixes, not performance tuning:

- `652`: ensures each frag-list segment has enough headroom before tunnel headers are pushed.
- `654-01`: copy-on-write protection before TCP fraglist fallback rewrites the TCP checksum.
- `654-02`: use the regular segmentation path when fraglist GSO cannot safely preserve tunnel checksums or CHECKSUM_PARTIAL semantics.

These changes may only exercise on particular fraglist-GRO/tunnel/offload paths. They do not specifically optimize Tailscale or Moonlight. Build-time application is mandatory; runtime benefit is not assumed.
