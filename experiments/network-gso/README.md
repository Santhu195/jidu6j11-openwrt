# Generic networking changes from OpenWrt PR #27039

The full PR is merged through `EXTRA_PRS=27039` in `scripts/prepare.sh`. This includes the selected generic fraglist GSO correctness patches (652, 654-01, 654-02), the 680 encapsulated GSO / ipmr series, and the associated XFRM TCP fixed-ID patches. These are generic kernel correctness changes, not assumed latency optimizations for Tailscale or Moonlight.
