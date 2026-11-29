# QoSmate CAKE-MQ DiffServ8 test profile and game-flow audit

This is an **opt-in experiment** for the JIDU6611 router. Production remains on CAKE-MQ `diffserv4`. The selector does not change any setting at boot and does not install DSCP marking rules.

## 1. Baseline

Run:

```sh
qosmate-diffserv-profile status
jidu-wan-stream-diag
```

Expected production settings:

- `ROOT_QDISC=cake`
- `USE_MQ=1`
- ingress and egress priority queues both `diffserv4`
- QoSmate and autorate enabled

## 2. Select the DiffServ8 experiment

At a convenient maintenance moment, run:

```sh
qosmate-diffserv-profile test-diffserv8
```

The selector saves only the original ingress and egress priority queue values to `/etc/qosmate.d/qosmate-diffserv-profile.backup`, changes those two UCI options to `diffserv8`, restarts QoSmate, and verifies that the WAN and IFB root qdiscs are both `cake_mq` with `diffserv8`.

If applying or verifying the test fails, it attempts to restore the saved values. The backup is retained if rollback cannot be verified.

The selector does **not** change bandwidth/autorate limits, `USE_MQ`, NAT, host isolation, ACK filtering, DSCP washing, conntrack mark handling, firewall rules, Tailscale or AdGuard Home. The test selection persists over reboot until restored.

Restore the saved production profile with:

```sh
qosmate-diffserv-profile restore
```

Verify with:

```sh
qosmate-diffserv-profile status
/etc/init.d/qosmate status
tc -d qdisc show dev wan
tc -d qdisc show dev ifb-wan
```

Do not remove the backup while the test is active. The helper refuses to restart QoSmate if the service is disabled.

## 3. DiffServ8 tins

The Linux CAKE DiffServ8 codepoint groups are:

| CAKE tin | DSCP codepoints |
|---|---|
| Network Control | CS6, CS7 |
| Minimum Latency | EF, VA, CS5, CS4 |
| Interactive Shell | CS2, TOS1 |
| Low Latency Transactions | AF2x, TOS4 |
| Video Streaming | AF4x, AF3x, CS3 |
| Best Effort | CS0 and unclassified codepoints |
| High Throughput | AF1x, TOS2 |
| Background | CS1 |

CS5 is **not** its own tin: it shares Minimum Latency with CS4, EF and VA. DiffServ4 groups CS6 and CS5 together in its Voice tin. DiffServ8 therefore permits a useful experiment separating router-control traffic marked CS6 (AdGuard/NTP here) from gaming traffic marked CS5.

The repository carries the CAKE-MQ parent-handle tin-selection fix, which is relevant to DSCP tin selection on shared child qdiscs. Keep that patch during the DiffServ8 test.

## 4. A/B test method

Keep all other variables equal between DiffServ4 and DiffServ8:

- same autorate settings and measured link rates;
- same game/stream, client, Tailscale route, resolution, frame rate and codec;
- same competing upload/download workload;
- same test duration and ping reflectors.

Record for each profile:

1. Idle ping median, p95 and maximum.
2. Loaded ping median, p95 and maximum during stream-only, stream-plus-upload and stream-plus-download.
3. Moonlight network latency, jitter, frame pacing, decode time and dropped frames.
4. CAKE per-tin packets, drops, marks, backlog and overlimits on WAN and IFB.
5. Sustained upload and download throughput.

Keep DiffServ4 if DiffServ8 does not improve loaded latency/jitter without materially reducing throughput, fairness or stream quality. A different tin layout is not automatically better.

## 5. Patch 3: identify game traffic before assigning CS5

The former `Tailscale Gaming AF41` rule matched UDP source port 41641. That is the Tailscale transport port, not an application-level game identifier. It has been removed. Do not reintroduce it or blanket-mark Tailscale UDP as CS5.

While the actual Moonlight/Sunshine session is active, run:

```sh
jidu-game-flow-diag wan
```

The diagnostic reports DHCP/neighbour hints, associated Wi-Fi stations, Tailscale peer status, candidate Sunshine/Moonlight conntrack ports, WAN CAKE counters, the active router-output classifier, and a short read-only UDP packet sample across interfaces.

For a focused manual capture:

```sh
tcpdump -ni wan -c 120 -vv 'udp'
```

If traffic is forwarded through the router, compare with:

```sh
tcpdump -ni any -c 120 -vv 'udp'
```

Interpret captures carefully:

- Packets first seen on a LAN interface and then on WAN are forwarded client traffic.
- A WAN Tailscale UDP packet is normally the encrypted outer transport; it does not expose inner Sunshine/Moonlight application ports.
- DS field `0xa0` is CS5 when ECN is zero; `0xc0` is CS6; `0x88` is AF41.
- A confirmed client/source IP plus stable destination/port or a dedicated gaming peer is required before adding a targeted CS5 rule.

Do not add a CS5 marking rule until the active session's real packet path and outer DSCP/five-tuple are identified. A blanket UDP or UDP/41641 rule can promote unrelated VPN traffic and defeat the intended classification.

## 6. Firmware-persistent router classification

The Linux 6.18.65 firmware preparation step applies
`patches/qosmate/0001-preserve-ct-marks-and-classify-router-output.patch`
to the pinned QoSmate v1.9.0 backend. It first verifies the upstream backend
commit, checks that the patch applies cleanly, and runs
`scripts/verify-qosmate-classification.sh` before building the package.

The patch makes the live-router changes survive firmware upgrades:

- QoSmate stores IPv4 and IPv6 DSCP in conntrack without clearing Tailscale
  or other upper conntrack-mark bits. It owns only bits 0-5 and bit 7.
- A dedicated output-hook chain marks AdGuard Home UID 853 and router-originated
  UDP destination port 123 as CS6 on WAN, for both IPv4 and IPv6.
- AdGuard UID 853 is fixed by the pinned OpenWrt packages feed's
  `USERID:=adguardhome=853:adguardhome=853` package definition.
- The chain is generated into QoSmate's own `inet dscptag` table, so QoSmate
  recreates it whenever the service regenerates its nftables rules.

This does not add a gaming CS5 rule. The game-flow audit must identify the
actual client, packet path and marking before a targeted CS5 rule is authored.
The firmware patch is applied to the pinned backend during each clean build;
an independent in-place QoSmate backend self-update can replace the patched
script and would require the patch to be reapplied.

## 7. Safety

- Production remains `diffserv4` until a human explicitly runs `test-diffserv8`.
- `restore` writes back the exact two saved production values and verifies both qdiscs.
- The profile selector does not change QoSmate's backend or any active router settings.
- Installing the helper or booting the firmware does not restart QoSmate or alter a live qdisc.
- The game-flow diagnostic is read-only.
