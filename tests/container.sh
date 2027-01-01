#!/usr/bin/env bash
# tests/cycle.sh inside IMAGE, with systemd running: tests/container.sh debian:13
set -euo pipefail
cd "$(dirname "$0")/.."
case $1 in
  *debian* | *ubuntu* | *mint*) prepare='apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq systemd systemd-sysv dbus dbus-user-session sudo network-manager curl' ;;
  *fedora*) prepare='dnf install -y -q systemd dbus-daemon sudo NetworkManager findutils util-linux' ;;
  *opensuse*) prepare='for i in 1 2 3; do zypper -nq --gpg-auto-import-keys refresh; zypper -nq install systemd dbus-1 sudo NetworkManager curl util-linux gawk findutils && break; sleep 5; done; command -v sudo' ;;
  *arch*) prepare='pacman -Syu --noconfirm --needed base-devel git sudo networkmanager' ;;
esac
docker build -q -t airdrop-test - <<D
FROM $1
RUN $prepare
RUN useradd -m tester; mkdir -p /etc/sudoers.d; echo 'tester ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/tester; systemctl enable NetworkManager || true
CMD ["/usr/lib/systemd/systemd"]
D
docker rm -f airdrop-test >/dev/null 2>&1 || true
docker run -d --name airdrop-test --privileged --tmpfs /run --tmpfs /tmp:exec -v "$PWD:/repo:ro" airdrop-test >/dev/null
trap 'docker rm -f airdrop-test >/dev/null' EXIT
for _ in $(seq 60); do docker exec airdrop-test systemctl is-active --quiet NetworkManager 2>/dev/null && break; sleep 1; done
docker exec airdrop-test systemctl is-active NetworkManager
docker exec airdrop-test loginctl enable-linger tester
uid=$(docker exec airdrop-test id -u tester); for _ in $(seq 30); do docker exec airdrop-test test -S "/run/user/$uid/bus" && break; sleep 1; done
docker exec -u tester -e "XDG_RUNTIME_DIR=/run/user/$uid" -e "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" \
  -e USER=tester -e HOME=/home/tester -e "AIRDROP_LINUX_CARD=$AIRDROP_LINUX_CARD" -e "AIRDROP_LINUX_LIBEXEC=${AIRDROP_LINUX_LIBEXEC:-}" airdrop-test bash /repo/tests/cycle.sh
