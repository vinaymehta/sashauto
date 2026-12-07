#!/usr/bin/env bash
# Keeps inbound SSH (:22) and the web server (:80) -- and their reply traffic --
# on the box's REAL uplink while an openvpn tunnel (ExpressVPN pushes
# `redirect-gateway def1`) has taken over the default route. Without this, the
# replies to connections that arrived on the real interface try to leave via
# tun0, get dropped as asymmetric, and the box becomes unreachable over SSH/HTTP
# until the VPN disconnects. VpnSplitRouter (app/services/vpn_split_router.rb)
# drives this script: `setup` after capturing the real gateway, `teardown` after
# the tunnel is killed.
#
# How it works: a connection that ARRIVES on one of the protected local ports is
# given a connmark; that mark is restored onto every packet of the connection;
# a policy-routing rule sends marked packets out a dedicated table whose default
# route is the real gateway/interface -- never the tunnel. Everything else keeps
# following the VPN's default route.
#
#   sudo bin/vpn_split_routing.sh setup <real_iface> <real_gateway> "<ports>"
#   sudo bin/vpn_split_routing.sh teardown
#
# Idempotent: setup can be re-run (openvpn can reset routes on connect, so
# VpnSplitRouter#reapply! calls it again), and teardown is safe when nothing is
# set up. Must run as root.
set -uo pipefail

TABLE=200   # dedicated routing table id (its default route is the real uplink)
MARK=0x1    # conn/packet mark for the protected (SSH/HTTP) traffic
PRIO=100    # ip-rule priority: evaluated before the main table

die() { echo "vpn_split_routing: $*" >&2; exit 1; }

# Append an iptables rule only if an identical one is not already present.
add_rule() {
  local table="$1" chain="$2"
  shift 2
  iptables -t "$table" -C "$chain" "$@" 2>/dev/null || iptables -t "$table" -A "$chain" "$@"
}

# Delete every CONNMARK rule this script installed in a mangle chain.
del_marks() {
  local chain="$1" line rule
  iptables -t mangle -S "$chain" 2>/dev/null | grep -- 'CONNMARK' | while read -r line; do
    rule="${line/#-A/-D}"
    # shellcheck disable=SC2086
    iptables -t mangle $rule 2>/dev/null || true
  done
}

RP_SAVE=/run/vpn_split_routing.rp_filter   # original rp_filter values, restored on teardown

# Strict reverse-path filtering (rp_filter=1) drops inbound SSH/HTTP packets once
# the VPN owns the default route (the "return path" to the client now looks like
# tun0, not the real NIC). Switch to loose mode (2) while the VPN is up and
# remember the original values so teardown can restore them.
rp_loosen() {
  local iface="$1" k cur
  for k in all "$iface"; do
    cur=$(sysctl -n "net.ipv4.conf.$k.rp_filter" 2>/dev/null) || continue
    grep -q "^$k=" "$RP_SAVE" 2>/dev/null || echo "$k=$cur" >> "$RP_SAVE"
    [ "$cur" = "1" ] && sysctl -qw "net.ipv4.conf.$k.rp_filter=2" 2>/dev/null
  done
  return 0
}

rp_restore() {
  [ -f "$RP_SAVE" ] || return 0
  local k v
  while IFS='=' read -r k v; do
    [ -n "$k" ] && sysctl -qw "net.ipv4.conf.$k.rp_filter=$v" 2>/dev/null
  done < "$RP_SAVE"
  rm -f "$RP_SAVE"
  return 0
}

setup() {
  local iface="${1:-}" gateway="${2:-}" ports="${3:-}"
  [ -n "$iface" ] && [ -n "$gateway" ] && [ -n "$ports" ] || die "usage: setup <iface> <gateway> \"<ports>\""

  rp_loosen "$iface"

  # The dedicated table's default route is the REAL uplink, never the tunnel.
  ip route replace default via "$gateway" dev "$iface" table "$TABLE" || die "could not set default route in table $TABLE"

  # Marked packets use that table (add the rule only once).
  ip rule list | grep -q "fwmark $MARK lookup $TABLE" || ip rule add fwmark "$MARK" table "$TABLE" priority "$PRIO"

  # Mark new connections that arrive on a protected port, remembered on the whole
  # connection so the replies get routed back out the real uplink.
  local p
  for p in $ports; do
    add_rule mangle PREROUTING -p tcp --dport "$p" -m conntrack --ctstate NEW -j CONNMARK --set-mark "$MARK"
    add_rule mangle OUTPUT -p tcp --sport "$p" -m conntrack --ctstate NEW -j CONNMARK --set-mark "$MARK"
  done

  # Belt and braces: mark every connection arriving on the real NIC that has no
  # mark yet -- NOT only NEW ones. A connection that was already open when the VPN
  # started (e.g. the admin's existing SSH/rails-console session) never produces a
  # NEW packet again, so a NEW-only rule leaves it unmarked and its replies go into
  # the tunnel: that session then freezes/drops (and kills a console job with it).
  # Connections the box itself starts (the scraper browser) get their replies on
  # tun0, not here, so they still go through the VPN.
  add_rule mangle PREROUTING -i "$iface" -m connmark --mark 0 -j CONNMARK --set-mark "$MARK"

  # Restore each connection's mark onto its packets, inbound and outbound. This
  # MUST come after the set-mark rules above: otherwise the very first (SYN)
  # packet of a new connection is routed unmarked, i.e. into the tunnel.
  add_rule mangle PREROUTING -j CONNMARK --restore-mark
  add_rule mangle OUTPUT -j CONNMARK --restore-mark

  ip route flush cache
}

teardown() {
  while ip rule list | grep -q "fwmark $MARK lookup $TABLE"; do
    ip rule del fwmark "$MARK" table "$TABLE" priority "$PRIO" 2>/dev/null || break
  done
  ip route flush table "$TABLE" 2>/dev/null || true
  del_marks PREROUTING
  del_marks OUTPUT
  rp_restore
  ip route flush cache
}

case "${1:-}" in
  setup) shift; setup "$@" ;;
  teardown) teardown ;;
  *) die "usage: $0 setup <iface> <gateway> \"<ports>\" | teardown" ;;
esac
