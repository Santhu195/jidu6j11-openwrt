#!/bin/sh
set -eu
[ "$#" -eq 2 ] || { echo "usage: verify-adguardhome-backports.sh dnsforward.go filtering.go" >&2; exit 2; }
DNS="$1"
FILTER="$2"
[ -s "$DNS" ] && [ -s "$FILTER" ]

resolve=$(sed -n '/^func (s \*Server) Resolve/,/^}/p' "$DNS")
exchange=$(sed -n '/^func (s \*Server) Exchange/,/^}/p' "$DNS")
printf '%s\n' "$resolve" | grep -Fq 'prx := s.internalProxy'
printf '%s\n' "$resolve" | grep -Fq 's.serverLock.RUnlock()'
printf '%s\n' "$resolve" | grep -Fq 'return prx.LookupNetIP(ctx, net, host)'
! printf '%s\n' "$resolve" | grep -Fq 'defer s.serverLock.RUnlock()'
printf '%s\n' "$exchange" | grep -Fq 'prx := s.internalProxy'
printf '%s\n' "$exchange" | grep -Fq 'usePrivateRDNS := s.conf.UsePrivateRDNS'
printf '%s\n' "$exchange" | grep -Fq 's.serverLock.RUnlock()'
printf '%s\n' "$exchange" | grep -Fq 'if !usePrivateRDNS'
printf '%s\n' "$exchange" | grep -Fq 'prx.Resolve(ctx, dctx)'
! printf '%s\n' "$exchange" | grep -Fq 'defer s.serverLock.RUnlock()'
! grep -Fq '"runtime/debug"' "$FILTER"
! grep -Fq 'debug.FreeOSMemory()' "$FILTER"
grep -Fq 'initialized filtering engine' "$FILTER"
echo "AdGuard Home 1.0.0 DNS lock-scope and filter-reload fixes verified."
