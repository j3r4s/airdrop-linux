#!/usr/bin/env bash
# Install, check, install again, uninstall. Run as a normal user with passwordless sudo, on a machine
# you can throw away. AIRDROP_LINUX_CARD says which Wi-Fi card to pretend: "wlan0 driver vendor:device".
set -euo pipefail
cd "$(dirname "$0")/.."
ok() { printf '  ok  %s\n' "$*"; }
bad() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
bcm=0; [[ $AIRDROP_LINUX_CARD != *14e4:43ba* ]] || bcm=1

# Devices that NetworkManager leaves to something else, such as the wired one on a server.
left_alone() { nmcli -t -f DEVICE,STATE device | grep ':unmanaged$' | grep -v awdl | sort || true; }
alone=$(left_alone)
same_network() {
  local d taken=
  sleep 1
  while IFS=: read -r d _; do [[ -z $d || ! -e /sys/class/net/$d ]] || taken+=" $d"; done < <(comm -23 <(echo "$alone") <(left_alone))
  [[ -z $taken ]] || bad "NetworkManager has taken over:$taken"
  ok "NetworkManager leaves the same devices alone"
}

check() {
  local f j
  same_network
  for f in /usr/bin/omdrop /usr/lib/omdrop-core/* /usr/bin/owly /usr/lib/omdrop-owl/omdrop-owl /usr/lib/owly/owlyd /usr/libexec/owly/owlyd; do
    [[ -e $f ]] || continue
    if ldd "$f" 2>&1 | grep 'not found' | grep -v 'weak version'; then bad "$f can't load"; fi
  done
  /usr/bin/omdrop help >/dev/null; ok "omdrop runs"
  for f in /usr/lib/omdrop/radio /usr/lib/omdrop/radio/*; do
    [[ $(stat -Lc %u "$f") == 0 && $(($(stat -Lc %a "$f") % 100 / 10 & 2)) == 0 ]] || bad "$f must be root's alone"
  done
  j=$(/usr/lib/omdrop/radio/probe --json); echo "      $j"
  if ((bcm)); then grep -q '"backend":"bcm43602"' <<<"$j" || bad "probe"
  else
    grep -q '"backend":"owl"' <<<"$j" || bad "probe"
    if grep -q "isn't running" <<<"$j"; then systemctl status owlyd --no-pager || true; bad "owlyd does not start"; fi
    systemctl is-active --quiet owlyd || bad "owlyd is not running"; ok "D-Bus starts owlyd"
  fi
  /usr/bin/omdrop doctor --json; ok "omdrop doctor runs"
  receiver
}

# The real receiver, on a pretend awdl0: does it start here, and answer over TLS?
receiver() {
  local a code
  sudo ip link add awdl0 type dummy; sudo ip link set awdl0 up
  a=$(ip -6 -o addr show dev awdl0 scope link | awk '{print $4}' | cut -d/ -f1)
  systemctl --user start airdrop-receiver.service || { journalctl --user -u airdrop-receiver --no-pager | tail -20; bad "the receiver does not start"; }
  for _ in $(seq 30); do
    code=$(curl -sk -m 5 -o /dev/null -w '%{http_code}' -X POST "https://[$a%25awdl0]:8771/Discover" || true)
    [[ $code == 000 ]] || break
    sleep .5
  done
  nmcli -g GENERAL.STATE device show awdl0 | grep unmanaged || bad "NetworkManager does not leave awdl0 alone"
  systemctl --user stop airdrop-receiver.service; sudo ip link del awdl0
  [[ $code != 000 ]] || bad "the receiver does not answer"
  ok "the receiver answers over TLS (HTTP $code)"
}

echo "== install"; bash install.sh --yes; check
echo "== install again"; bash install.sh --yes; check
echo "== a different card"                # the other backend replaces this one, and back
mine=$AIRDROP_LINUX_CARD had=$bcm
if ((bcm)); then
  bcm=0 AIRDROP_LINUX_CARD=$'wlan0 iwlwifi 8086:095a\nwlan1 mt76x2u 0e8d:7612'; export AIRDROP_LINUX_CARD
  bash install.sh --yes; check
  grep -qx 'station = "wlan1"' /etc/owly/radio.toml || bad "Owly isn't told which card to use"
  AIRDROP_LINUX_CARD='wlan0 mt76x2u 0e8d:7612' bash install.sh --yes
  [[ ! -e /etc/owly/radio.toml ]] || bad "Owly still looks for the card that is gone"
  ok "Owly's settings follow the card"
else
  bcm=1 AIRDROP_LINUX_CARD='wlan0 brcmfmac 14e4:43ba'; export AIRDROP_LINUX_CARD
  bash install.sh --yes; check
fi
bcm=$had AIRDROP_LINUX_CARD=$mine; bash install.sh --yes; check

echo "== uninstall"; sudo cp -r /var/lib/airdrop-linux /tmp/state; bash install.sh --uninstall --yes
if [[ -f /tmp/state/files ]]; then
  while read -r f; do [[ ! -e $f && ! -L $f ]] || bad "$f is still there"; done < /tmp/state/files
fi
for f in /usr/bin/omdrop /usr/bin/owly /usr/lib/omdrop /usr/lib/omdrop-core /usr/share/omdrop /var/lib/airdrop-linux /etc/owly ~/.config/systemd/user/airdrop-receiver.service; do
  [[ ! -e $f ]] || bad "$f is still there"
done
ok "nothing is left"
same_network
