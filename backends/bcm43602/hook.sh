# shellcheck shell=bash
# Sourced by every hook in radio/ (omdrop's docs/backend-contract.md).
LIB=/usr/lib/omdrop; CONF=${OMDROP_CONF:-/etc/omdrop}; RUN=/run/awdl-discoverable; UNIT=omdrop-bcm43602; BEAT=$RUN/bcm43602.heartbeat
umask 022
log(){ printf '%s\n' "$*" >&2; }
die(){ local rc=$1; shift; log "$*"; exit "$rc"; }
root(){ (( EUID == 0 )) || die 2 "this hook needs root"; }
active(){ systemctl is-active --quiet "$UNIT"; }
ready(){ [[ -e $RUN/bcm43602.ready ]] && ip -6 -o addr show dev awdl0 scope link 2>/dev/null | grep -q fe80; }
halt(){ systemctl stop "$UNIT" 2>/dev/null; systemctl reset-failed "$UNIT" 2>/dev/null; rm -f "$RUN/bcm43602.ready" "$BEAT"; }
beat(){ local t; t=$(mktemp "$RUN/.beat.XXXXXX") && mv -fT "$t" "$BEAT"; }
