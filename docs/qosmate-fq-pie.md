# Optional FQ-PIE support in QoSmate

This firmware integration adds FQ-PIE as an opt-in HFSC leaf-qdisc choice to
the pinned QoSmate v1.9.0 backend and LuCI frontend.

## Scope and defaults

- The HFSC Game Queue Discipline selector gains FQ-PIE.
- The HFSC Non-Game Queue Discipline selector gains FQ-PIE.
- Existing defaults remain unchanged: pfifo for game traffic and fq_codel
  for non-game traffic.
- The current CAKE/CAKE-MQ profile and classification behavior are unchanged.
- In Hybrid mode, the game selector controls the realtime class. The
  non-game selector is unused because Hybrid uses its own CAKE/bulk layout.

## Parameters

QoSmate calculates its existing FQ-CoDel target as TARG. The FQ-PIE target
uses the 3:1 mapping proposed in QoSmate PR #38:

FQ-PIE target = 3 * TARG

PIE's probability-update interval is independent of target and stays at
15 ms; it is not multiplied by three. The memory limit follows QoSmate's
existing 200-ms-of-configured-link-rate policy, with a minimum of ten MTUs.
The quantum follows the same two-MTU policy as the FQ-CoDel configuration.
ECN remains at the Linux FQ-PIE default (disabled).

The backend package depends on kmod-sched-fq-pie, which pulls in the PIE
scheduler module. The firmware configuration also explicitly selects this
kernel module.

## Expected benefit and limitations

FQ-PIE combines per-flow queueing with PIE AQM. It may reduce queue buildup
within an HFSC class under contention and prevent one busy flow from
monopolizing that class. It is not guaranteed to outperform FQ-CoDel, and
a single low-rate game flow may show little difference.

This does not reduce Wi-Fi airtime contention or retransmissions. If a
wireless client has high ping to the router's own LAN address, that is a
first-hop Wi-Fi symptom and WAN AQM cannot fix it. This integration also
does not alter the currently active CAKE-MQ path.

## Required A/B test

Keep the normal CAKE-MQ profile as the baseline. For an HFSC comparison,
use identical upload/download rates, test endpoints and traffic mix:

1. Run FQ-CoDel for the game and non-game classes.
2. Repeat with FQ-PIE for the game class and FQ-CoDel for non-game classes.
3. Optionally test FQ-PIE for both classes.
4. Record idle ping, ping during upload and download saturation, game-flow
   jitter/loss, and tc qdisc backlog/drop/ECN counters. Repeat each profile
   at least three times.
5. Test wired and Wi-Fi clients with the same radio channel and locations.

Keep FQ-PIE only if it lowers loaded latency or jitter without unacceptable
loss or throughput regression. Investigate Wi-Fi separately if large spikes
remain on local client-to-router pings.
