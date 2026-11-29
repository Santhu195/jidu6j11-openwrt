#!/usr/bin/env bash
# Verify the ksmbd backport series against the prepared Linux source tree.
set -euo pipefail

tcp_src="${1:?usage: verify-ksmbd-backports.sh transport_tcp.c smb2pdu.c}"
smb2_src="${2:?usage: verify-ksmbd-backports.sh transport_tcp.c smb2pdu.c}"

for source in "$tcp_src" "$smb2_src"; do
  if [ ! -s "$source" ]; then
    echo "::error::Prepared ksmbd source file is missing or empty: $source"
    exit 1
  fi
done

require_marker() {
  local marker="$1"
  local source="$2"
  local description="$3"
  if ! grep -Fq "$marker" "$source"; then
    echo "::error::ksmbd backport verification failed: $description"
    echo "Missing marker: $marker"
    echo "Source: $source"
    exit 1
  fi
}

# These two changes are already part of upstream Linux 6.18.65; assert that
# the stable source still has their functional behavior after patching.
require_marker 'kernel_accept(iface->ksmbd_socket, &client_sk, 0)' "$tcp_src" \
  "blocking listener accept from the 500 backport"
require_marker 'get_task_struct(kthread);' "$tcp_src" \
  "listener task reference from the 504 backport"
require_marker 'kthread_stop_put(kthread);' "$tcp_src" \
  "safe listener task stop from the 504 backport"
require_marker 'ksmbd_tcp_stop_listener(iface);' "$tcp_src" \
  "centralized listener teardown from the 504 backport"

# These two OpenWrt backports are not included in the 6.18.65 stable source
# and must remain applied by the generic backport-6.18 patch series.
require_marker 'sk_net_refcnt_upgrade(ksmbd_socket->sk);' "$tcp_src" \
  "TCP net namespace reference upgrade from the 503 backport"
require_marker 'smb2_get_sign_rsp_iov' "$smb2_src" \
  "multi-iovec SMB response signing from the 502 backport"

if grep -Eq 'SOCK_NONBLOCK|sock_release_lock|ksmbd_tcp_rcv_timeout|ksmbd_tcp_snd_timeout' "$tcp_src"; then
  echo "::error::Obsolete ksmbd listener polling/locking code remains in the prepared source"
  exit 1
fi

echo "::notice::ksmbd backports verified: upstream 500/504 behavior plus OpenWrt 502/503"
