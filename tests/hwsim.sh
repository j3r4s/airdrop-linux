#!/usr/bin/env bash
# Turns AirDrop on for real, on the kernel's simulated Wi-Fi card: Omdrop, its hooks, owlyd, awdl0 and the
# receiver together, and what goes over the (simulated) air. Needs mac80211_hwsim; for throwaway machines.
set -euo pipefail
cd "$(dirname "$0")/.."
bad() { printf 'FAIL  %s\n' "$*" >&2; sudo journalctl -u owlyd --no-pager | tail -40; journalctl --user --no-pager | tail -20; exit 1; }
sudo modprobe mac80211_hwsim radios=1
sudo iw reg set US
sudo mkdir -p /etc/owly
printf '[drivers.mac80211_hwsim]\nstatus = "untested"\nmode = "exclusive"\nchannels = [6]\n' | sudo tee /etc/owly/drivers.toml
# There is no one at this screen to type a password.
sudo mkdir -p /etc/polkit-1/rules.d
echo 'polkit.addRule(function(a, s) { return polkit.Result.YES; });' | sudo tee /etc/polkit-1/rules.d/00-test.rules >/dev/null
sudo systemctl restart polkit
bash install.sh --check
bash install.sh --yes --try-untested
/usr/bin/owly doctor || true
/usr/bin/omdrop on 2 || bad "omdrop on"
if command -v firewall-cmd >/dev/null; then sudo firewall-cmd --get-zone-of-interface=awdl0 | grep airdrop || bad "the firewall is closed"; fi
if command -v ufw >/dev/null && sudo ufw status | grep -q '^Status: active'; then sudo ufw status | grep 8771 || bad "the firewall is closed"; fi
ip -6 addr show dev awdl0 | grep fe80 || bad "awdl0 has no address"
systemctl --user is-active airdrop-receiver || bad "the receiver is not running"
/usr/bin/omdrop status
sudo ip link set hwsim0 up
# Immediate: its buffer is sometimes never handed over in a virtual machine.
sudo timeout 10 tcpdump --immediate-mode -i hwsim0 -c 3 -w /tmp/air.pcap 'wlan addr3 00:25:00:ff:94:73' || bad "no AirDrop frames on the air"
/usr/bin/omdrop off || bad "omdrop off"
[[ ! -e /sys/class/net/awdl0 ]] || bad "awdl0 is still there"
echo "  ok  AirDrop went on, sent its frames, and went off"
bash install.sh --uninstall --yes
[[ ! -e /usr/bin/omdrop && ! -e /var/lib/airdrop-linux ]] || bad "something is left after removing it"
if command -v firewall-cmd >/dev/null; then ! sudo firewall-cmd --permanent --get-zones | grep -w airdrop || bad "the firewall zone is left"; fi
if command -v ufw >/dev/null; then ! sudo ufw status | grep 8771 || bad "the firewall rule is left"; fi
echo "  ok  removed"
