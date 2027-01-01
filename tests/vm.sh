#!/usr/bin/env bash
# tests/hwsim.sh in a virtual machine with SYSTEM's own kernel: tests/vm.sh fedora|debian|ubuntu. For GitHub's runners.
set -euo pipefail
cd "$(dirname "$0")/.."
list=https://dl.fedoraproject.org/pub/fedora/linux/releases
case $1 in
  fedora)
    v=$(curl -fsSL $list/ | grep -oE 'href="[0-9]+/"' | grep -oE '[0-9]+' | sort -n | tail -1); dir=$list/$v/Cloud/x86_64/images/
    url=$dir$(curl -fsSL "$dir" | grep -oE 'Fedora-Cloud-Base-Generic-[0-9.-]+x86_64\.qcow2' | head -1)
    # shellcheck disable=SC2016
    prepare='sudo dnf install -y -q "kernel-modules-internal-$(uname -r)" "kernel-modules-$(uname -r)" NetworkManager-wifi wpa_supplicant firewalld polkit tcpdump iw && sudo systemctl start firewalld && getenforce' ;;
  debian)
    url=https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2
    prepare='sudo apt-get update -qq && sudo apt-get install -y -qq network-manager wpasupplicant tcpdump iw polkitd >/dev/null && sudo systemctl start NetworkManager' ;;
  ubuntu)
    url=https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img
    # shellcheck disable=SC2016
    prepare='sudo apt-get update -qq && sudo apt-get install -y -qq network-manager wpasupplicant tcpdump iw "linux-modules-extra-$(uname -r)" >/dev/null && sudo systemctl start NetworkManager && sudo ufw allow 22 && sudo ufw --force enable' ;;
esac
w=$(mktemp -d)
sudo apt-get update -qq; sudo apt-get install -y -qq qemu-system-x86 qemu-utils cloud-image-utils >/dev/null
echo "$url"; curl -fsSL --retry 3 -o "$w/disk" "$url"; qemu-img resize -q "$w/disk" +8G
ssh-keygen -q -t ed25519 -N '' -f "$w/key"
cat > "$w/user-data" <<U
#cloud-config
users: [{name: tester, shell: /bin/bash, sudo: "ALL=(ALL) NOPASSWD:ALL", ssh_authorized_keys: ["$(cat "$w/key.pub")"]}]
U
cloud-localds "$w/seed" "$w/user-data"
sudo qemu-system-x86_64 -enable-kvm -cpu host -smp 4 -m 4096 -display none -daemonize -serial "file:$w/console" \
  -drive "file=$w/disk,if=virtio,format=qcow2" -drive "file=$w/seed,if=virtio,format=raw" -nic user,model=virtio,hostfwd=tcp:127.0.0.1:2222-:22
run() { ssh -q -i "$w/key" -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 tester@127.0.0.1 "$@"; }
for _ in $(seq 60); do run true && break; sleep 2; done
run 'cloud-init status --wait >/dev/null; uname -r' || { sudo tail -30 "$w/console"; exit 1; }
tar -cz --exclude=.git . | run 'mkdir repo && tar -xz -C repo'
run "$prepare"
run 'bash repo/tests/hwsim.sh'
