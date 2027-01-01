#!/usr/bin/env bash
# AirDrop for Linux: installs Omdrop and the radio backend that fits this computer's Wi-Fi card.
#
#   curl -fsSL https://raw.githubusercontent.com/j3r4s/airdrop-linux/main/install.sh | bash
#
# Options go after `bash -s --`, for example: ... | bash -s -- --check
#
#   --check          say what would happen on this computer, and change nothing
#   --yes            don't ask before installing
#   --try-untested   also install on a card that is untested or known not to work
#   --airdrop-icon   Omarchy only: rings instead of Omdrop's own icon in the bar
#   --uninstall      remove Omdrop and the radio backend
#
# Run it as your normal user. It asks for your password (sudo) when it needs it.
# Everything is inside functions, so a download that is cut off does nothing.
set -euo pipefail
umask 022

VERSION=0.3.1
REPO=j3r4s/airdrop-linux

OMDROP=1.0.2
OMDROP_URL=https://github.com/netmojo-systems/omdrop-plugin/releases/download/v$OMDROP/omdrop-$OMDROP-1-x86_64.pkg.tar.zst
OMDROP_SHA=b00abf7a37c8937ea3ed560e37bc5ce247b97cb72726e1347a068d12fb4edf09

OWLY=0.5.0
OWLY_URL=https://github.com/t4t5/owly/releases/download/v$OWLY/omdrop-owl-$OWLY-x86_64.tar.gz
OWLY_SHA=b2c36ab58ef9fe000c5b5a2d34e2a21d53ebd2883bb07f044446dd13254ae249
OWLY_AUR=https://aur.archlinux.org/omdrop-owl-bin.git
OWLY_AUR_COMMIT=fc30f268a1bdc35495c21b4e263e2ac84ad1bcb4

STATE=/var/lib/airdrop-linux          # what we installed, for updates and --uninstall
HOOKS=/usr/lib/omdrop/radio
NMCONF=/usr/lib/NetworkManager/conf.d/99-awdl-unmanaged.conf     # comes with the BCM43602 backend
CARDS_HELP=https://github.com/$REPO#wi-fi-cards
WORK=
SELF=${BASH_SOURCE[0]:-}                # empty under `curl | bash`; inside a function it would be "bash"

if [[ -t 1 ]]; then B=$'\e[1m' R=$'\e[31m' Y=$'\e[33m' G=$'\e[32m' N=$'\e[0m'; else B='' R='' Y='' G='' N=''; fi
step() { printf '%s==>%s %s%s\n' "$G" "$N$B" "$*" "$N"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '%s  ! %s%s\n' "$Y" "$*" "$N" >&2; }
die() { printf '%serror:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# Under `curl | bash`, standard input is this script, so questions go to the terminal.
ask() {
  ((YES)) && return 0
  local a
  { exec 3<>/dev/tty; } 2>/dev/null || die "There is no terminal to ask on. Add --yes to go ahead without asking."
  printf '%s%s [y/N]%s ' "$B" "$1" "$N" >&3
  read -r a <&3 || a=
  exec 3>&-
  [[ $a == [yY]* ]]
}

root() { if have sudo; then sudo "$@"; else doas "$@"; fi; }
# Run a function of ours as root, with its arguments.
root_fn() { local f=$1; shift; root bash -c "set -euo pipefail; umask 022; STATE=$STATE; $(declare -f "$f"); $f \"\$@\"" "$f" "$@"; }

# ---------------------------------------------------------------- Wi-Fi cards

# Every Wi-Fi card, one per line: interface, driver, bus ID (vendor:device).
cards() {
  if [[ -n ${AIRDROP_LINUX_CARD:-} ]]; then printf '%s\n' "$AIRDROP_LINUX_CARD"; return; fi     # for tests: "wlan0 driver id"
  local n d id
  for n in /sys/class/net/*; do
    [[ -e $n/phy80211 && -e $n/device ]] || continue
    case ${n##*/} in awdl* | owly* | p2p*) continue ;; esac
    d=$(readlink -f "$n/device"); id=
    if [[ -r $d/vendor && -r $d/device ]]; then id=$(<"$d/vendor"):$(<"$d/device"); id=${id//0x/}
    elif [[ -r $d/../idVendor ]]; then id=$(<"$d/../idVendor"):$(<"$d/../idProduct"); fi
    printf '%s %s %s\n' "${n##*/}" "$(basename "$(readlink -f "$n/device/driver")")" "${id:--}"
  done
}

# classify DRIVER ID: sets BACKEND (bcm43602, owly or none), STATUS (tested, untested, broken or none),
# WIFI (what happens to the Wi-Fi connection meanwhile) and NOTE.
# The Owly part follows crates/owly-radio/drivers.toml of the version above: first the ID, then the driver.
classify() {
  local shared="stays connected. AirDrop only works while it is on channel 6, 44 or 149"
  local off="disconnects while AirDrop is on, and comes back afterwards"
  BACKEND=owly STATUS=tested WIFI=$off NOTE=
  case $2 in
    14e4:43ba) BACKEND=bcm43602 WIFI="stays connected on channel 6, 36 or 44; on other channels it disconnects while AirDrop is on"
      NOTE="Broadcom BCM43602 (2015-2017 MacBooks)."; return ;;
    14e4:43a0) BACKEND=none STATUS=none NOTE="Broadcom BCM4360. There is a separate project for it, for Arch Linux only: https://github.com/bydash-xyz/omdrop-bcm4360"; return ;;
    14e4:43a3) BACKEND=none STATUS=none NOTE="Broadcom BCM4350. There is a separate project for it: search GitHub for bcm4350-airdrop-linux."; return ;;
    14e4:4464) BACKEND=none STATUS=none NOTE="Broadcom BCM4364 (Macs with a T2 chip). It needs a special kernel: https://github.com/23rd/omdrop-kait2en-radio"; return ;;
    14e4:4425 | 14e4:4433 | 14e4:4434) BACKEND=none STATUS=none NOTE="Apple Silicon Mac. There is a separate driver for it: https://github.com/netmojo-systems/omdrop-awdl"; return ;;
    14c3:7927) STATUS=broken NOTE="MediaTek MT7927: it never hears the phone."; return ;;
    8086:51f0) WIFI="stays connected"; return ;;
    8086:095a | 8086:24fb | 8086:24f3) STATUS=broken NOTE="This Intel card's firmware crashes or stalls."; return ;;
    8086:24fd) STATUS=untested NOTE="Intel 8265: it has worked, with pauses of about a second every 10 seconds."; return ;;
  esac
  case $1 in
    brcmfmac | brcmsmac | wl | b43) BACKEND=none STATUS=none NOTE="No AirDrop driver exists for this Broadcom card." ;;
    mt7925e | rtw89_8851be | rtw89_8852ae | rtw89_8852be | rtw89_8852ce) WIFI=$shared ;;
    ath9k) WIFI="stays connected. AirDrop only works while it is on channel 6" ;;
    iwlwifi) NOTE="Transfers are slow on Intel cards: 10-17 seconds for a photo." ;;
    mt76x2u | rtw88_8822be | rtw88_8822bu | rtw89_8922ae) ;;
    mt7921e) STATUS=untested NOTE="MediaTek MT7921/MT7922: unreliable, and it does not start on recent kernels (7.3)." ;;
    rtl8xxxu | rtw89_8852bu) STATUS=untested NOTE="It has worked on other computers." ;;
    ath9k_htc) STATUS=untested WIFI="stays connected. AirDrop only works while it is on channel 6" NOTE="It has worked on other computers." ;;
    rtw88_8821au | rtw88_8821ce) STATUS=broken NOTE="Realtek RTL8821: no transfer completes, and Wi-Fi can be lost afterwards." ;;
    ath11k_pci | ath12k_wifi7_pci) STATUS=broken NOTE="This Qualcomm card's driver can't do what AirDrop needs." ;;
    *) STATUS=untested WIFI=$shared NOTE="Nobody has reported on this card yet." ;;
  esac
}

# The best card of this computer. Sets IFACE, DRIVER, ID, FIRST (the first Wi-Fi interface) and classify's variables.
pick_card() {
  local i d id best=-1 rank
  FIRST='' IFACE='' DRIVER='' ID='' BACKEND='' STATUS=''
  while read -r i d id; do
    [[ -n $i ]] || continue
    FIRST=${FIRST:-$i}; classify "$d" "$id"
    case $STATUS in tested) rank=3 ;; untested) rank=2 ;; broken) rank=1 ;; *) rank=0 ;; esac
    if ((rank > best)); then best=$rank IFACE=$i DRIVER=$d ID=$id; fi
  done < <(cards)
  if [[ -n $IFACE ]]; then classify "$DRIVER" "$ID"; fi
}

# ------------------------------------------------------------------ the system

check_system() {
  ((EUID)) || die "Run this as your normal user, not as root. It asks for your password when it needs it."
  [[ $(uname -s) == Linux ]] || die "This is for Linux."
  have sudo || have doas || die "This needs sudo (or doas)."
  # shellcheck disable=SC1091
  OS=$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-${NAME:-Linux}}")
  # shellcheck disable=SC1091
  case $(. /etc/os-release 2>/dev/null; echo " ${ID:-} ${ID_LIKE:-} ") in
    *" nixos "*) die "NixOS is set up from its configuration, not by an installer. Owly has a module for it: https://github.com/t4t5/owly#readme" ;;
  esac
  case $(uname -m) in
    x86_64) ;;
    aarch64) die "This installs programs for 64-bit Intel and AMD computers. On an Apple Silicon Mac see https://github.com/netmojo-systems/omdrop-awdl, on other ARM computers https://github.com/t4t5/owly" ;;
    *) die "This works on 64-bit Intel and AMD computers only." ;;
  esac
  [[ -d /run/systemd/system ]] || die "This needs systemd, and $OS doesn't run it."
  libc=$(getconf GNU_LIBC_VERSION 2>/dev/null) || die "This needs glibc, and $OS uses another C library."
  libc=${libc#* }
  [[ $(printf '%s\n' 2.34 "$libc" | sort -V | head -1) == 2.34 ]] || die "$OS is too old: this needs glibc 2.34 (Ubuntu 22.04, Debian 12, or newer)."
  if [[ -e /run/ostree-booted ]] || findmnt -no OPTIONS -T /usr 2>/dev/null | grep -qE '(^|,)ro(,|$)'; then
    die "$OS has a read-only /usr, and Omdrop only works from there."
  fi
  PM=
  local p; for p in pacman apt-get dnf zypper; do
    # Debian has a game called pacman, and the real one is packaged elsewhere too: it must manage this system.
    [[ $p != pacman ]] || compgen -G '/var/lib/pacman/local/glibc-*' >/dev/null || continue
    if have $p; then PM=$p; break; fi
  done
  NM=0; if systemctl is-active --quiet NetworkManager; then NM=1; fi
}

# The package that has COMMAND here.
package_of() {
  case $PM:$1 in
    *:curl | *:tar | *:zstd | *:openssl | *:iw | *:hostapd) echo "$1" ;;
    apt-get:pkexec | zypper:pkexec) echo pkexec ;;
    *:pkexec) echo polkit ;;
    dnf:ip | dnf:ss) echo iproute ;;
    *:ip | *:ss) echo iproute2 ;;
    pacman:python3) echo python ;;
    *:python3) echo python3 ;;
    *:bluetoothctl) echo bluez ;;
    apt-get:notify-send) echo libnotify-bin ;;
    zypper:notify-send) echo libnotify-tools ;;
    *:notify-send) echo libnotify ;;
    *:wl-copy) echo wl-clipboard ;;
  esac
}

# Look in /usr/sbin too: it isn't on everyone's PATH.
have_any() { have "$1" || [[ -x /usr/sbin/$1 || -x /sbin/$1 ]]; }

install_tools() {
  local must=(curl tar zstd openssl pkexec ip ss) may=(bluetoothctl notify-send wl-copy) c p need=() nice=()
  if [[ $BACKEND == bcm43602 ]]; then must+=(python3 iw); else may+=(hostapd); fi
  for c in "${must[@]}"; do have_any "$c" || need+=("$(package_of "$c")"); done
  for c in "${may[@]}"; do have_any "$c" || nice+=("$(package_of "$c")"); done
  if [[ -z $PM ]]; then
    ((${#need[@]} == 0)) || die "Install these first, with your distribution's package manager: ${must[*]}"
    return 0
  fi
  ((${#need[@]} + ${#nice[@]})) || return 0
  step "Installing helper programs: $(printf '%s\n' "${need[@]}" "${nice[@]}" | sort -u | xargs)"
  [[ $PM != apt-get ]] || root apt-get update -qq || warn "apt-get update reported a problem; going on."
  if ((${#need[@]})); then pm_install "${need[@]}" || die "Your package manager could not install: ${need[*]}"; fi
  for p in "${nice[@]}"; do pm_install "$p" || warn "$p could not be installed. AirDrop works without it, with fewer features."; done
}

pm_install() { # quiet, unless it fails
  pm_run "$@" </dev/null >"$WORK/pm.log" 2>&1 || { tail -n 15 "$WORK/pm.log" >&2; return 1; }
}

pm_run() {
  case $PM in
    pacman) root pacman -S --needed --noconfirm "$@" ;;
    apt-get) root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "$@" ;;
    dnf) root dnf install -y -q "$@" ;;
    zypper) root zypper --non-interactive --quiet install --no-recommends "$@" ;;
  esac
}

# ------------------------------------------------------------------- downloads

fetch() { # URL SHA256 FILE
  curl -fsSL --proto '=https' --retry 3 --connect-timeout 20 -o "$3" "$1" || die "Could not download $1"
  echo "$2  $3" | sha256sum -c --status || die "$1 isn't the file this installer expects (wrong checksum), so it was not installed."
}

# This repository's own files: beside this script in a checkout, else the release with this script's version.
source_dir() {
  local here=$SELF
  if [[ -n $here && -f $here ]]; then
    here=$(cd "$(dirname "$here")" && pwd)
    if [[ -f $here/backends/bcm43602/bcm43602-awdld.py ]]; then SRC=$here; return; fi
  fi
  SRC=$WORK/src; mkdir -p "$SRC"
  curl -fsSL --proto '=https' --retry 3 --connect-timeout 20 "https://github.com/$REPO/archive/refs/tags/v$VERSION.tar.gz" \
    | tar -xz -C "$SRC" --strip-components=1 || die "Could not download this project's files."
}

# ------------------------------------------------- installing without a package

# Lays files out under $WORK/stage as they will be in /.
stage_omdrop() {
  fetch "$OMDROP_URL" "$OMDROP_SHA" "$WORK/omdrop.tar.zst"
  zstd -dqc "$WORK/omdrop.tar.zst" | tar -x -C "$WORK/stage" usr
}

stage_owly() {
  fetch "$OWLY_URL" "$OWLY_SHA" "$WORK/owly.tar.gz"
  tar -xzf "$WORK/owly.tar.gz" -C "$WORK/stage" --strip-components=1
  # The rest of usr/lib/omdrop is for Omdrop's old Python version.
  find "$WORK/stage/usr/lib/omdrop" -mindepth 1 -maxdepth 1 ! -name radio -exec rm -r {} +
  rm -f "$WORK/stage/usr/share/polkit-1/actions/io.github.t4t5.omdrop-owl.policy"
  # Under SELinux a service in /usr/lib may not use the Wi-Fi card; Owly's own rpm uses /usr/libexec.
  if [[ -e /sys/fs/selinux/enforce || -n ${AIRDROP_LINUX_LIBEXEC:-} ]]; then
    local unit=$WORK/stage/usr/lib/systemd/system/owlyd.service
    mkdir -p "$WORK/stage/usr/libexec"; mv "$WORK/stage/usr/lib/owly" "$WORK/stage/usr/libexec/owly"
    sed -i 's|^ExecStart=/usr/lib/owly/owlyd$|ExecStart=/usr/libexec/owly/owlyd|' "$unit"
    grep -q '^ExecStart=/usr/libexec/owly/owlyd$' "$unit" || die "Owly's service file isn't as expected."
  fi
}

stage_bcm43602() {
  local b=$SRC/backends/bcm43602 s=$WORK/stage/usr
  install -Dm644 -t "$s/lib/omdrop" "$b"/{awdl_engine.py,awdl_identity.py,brcm.py,hook.sh}
  install -Dm755 -t "$s/lib/omdrop" "$b/bcm43602-awdld.py"
  install -Dm755 -t "$s/lib/omdrop/radio" "$b"/radio/*
  install -Dm644 -t "$s/lib/NetworkManager/conf.d" "$b/99-awdl-unmanaged.conf"
  install -Dm644 -t "$s/lib/systemd/network" "$b/10-omdrop-bcm43602-awdl0.link"
  install -Dm644 -t "$s/share/licenses/omdrop-bcm43602" "$SRC/LICENSE" "$SRC/NOTICE"
}

# As root: copy STAGE over /, and remember the files. Refuses to replace a file that something else installed.
place_files() {
  local stage=$1 f taken=()
  mkdir -p "$STATE"; touch "$STATE/files"
  (cd "$stage" && find usr \( -type f -o -type l \) -printf '/%p\n' | sort) > "$STATE/files.new"
  while read -r f; do
    if [[ -e $f || -L $f ]] && ! grep -qxF "$f" "$STATE/files"; then taken+=("$f"); fi
  done < "$STATE/files.new"
  if ((${#taken[@]})); then
    rm -f "$STATE/files.new"
    if [[ ! -s $STATE/files ]]; then rm -f "$STATE/files"; rmdir "$STATE" 2>/dev/null || true; fi
    printf 'These files are already there, from another installation of Omdrop or Owly:\n' >&2
    printf '  %s\n' "${taken[@]:0:5}" >&2
    printf 'Remove that one first, then run this again. Nothing was replaced.\n' >&2
    return 1
  fi
  # Recorded before copying, so that an interrupted install can still be removed or repeated.
  sort -u "$STATE/files" "$STATE/files.new" > "$STATE/files.both"; mv "$STATE/files.both" "$STATE/files"
  sed 's|^/||' "$STATE/files.new" | tar -C "$stage" --owner=0 --group=0 -cf - -T - \
    | tar -C / --no-same-owner --keep-directory-symlink --unlink-first -xpf -
  comm -23 "$STATE/files" "$STATE/files.new" | while read -r f; do rm -f "$f"; done
  mv "$STATE/files.new" "$STATE/files"
  if command -v restorecon >/dev/null 2>&1; then restorecon -F -f "$STATE/files" 2>/dev/null || true; fi
}

# --------------------------------------------------------- installing on Arch

makepkg_in() { # DIR: build the PKGBUILD there and install it
  if ! have fakeroot || ! have makepkg || ! have git; then root pacman -S --needed --noconfirm base-devel git </dev/null; fi
  (cd "$1" && PKGDEST=$1 SRCDEST=$1 BUILDDIR=$1 makepkg -sf --noconfirm --needed </dev/null) || die "Building the package failed."
  local p; p=$(find "$1" -maxdepth 1 -name '*.pkg.tar*' ! -name '*-debug-*' | head -1)
  # The other backend, if we installed it for another card: the two can't be installed together.
  local o=omdrop-owl-bin; [[ $BACKEND != owly ]] || o=omdrop-bcm43602
  if grep -qx "$o" "$STATE/packages" 2>/dev/null && pacman -Q "$o" >/dev/null 2>&1; then root pacman -R --noconfirm "$o" </dev/null || die "pacman could not remove $o."; fi
  root pacman -U --needed --noconfirm "$p" </dev/null || die "pacman could not install the radio backend. If it names a conflict, remove that package first."
}

remember_package() { echo "$1" | root tee -a "$STATE/packages" >/dev/null; }

install_arch() {
  root mkdir -p "$STATE"
  local v; v=$(pacman -Q omdrop 2>/dev/null | cut -d' ' -f2) || true
  if [[ -z $v || $(vercmp "$v" "$OMDROP-1") -lt 0 ]]; then
    step "Installing Omdrop $OMDROP"
    fetch "$OMDROP_URL" "$OMDROP_SHA" "$WORK/omdrop-$OMDROP-1-x86_64.pkg.tar.zst"
    root pacman -U --needed --noconfirm "$WORK/omdrop-$OMDROP-1-x86_64.pkg.tar.zst" </dev/null || die "pacman could not install Omdrop."
    [[ -n $v ]] || remember_package omdrop
  fi
  ((!KEEP_BACKEND)) || return 0
  step "Installing the radio backend"
  if [[ $BACKEND == bcm43602 ]]; then
    local had=0; if pacman -Q omdrop-bcm43602 >/dev/null 2>&1; then had=1; fi
    mkdir -p "$WORK/pkg"; cp -r "$SRC"/backends/bcm43602/. "$SRC/LICENSE" "$SRC/NOTICE" "$SRC/packaging/arch/omdrop-bcm43602/PKGBUILD" "$WORK/pkg/"
    makepkg_in "$WORK/pkg"
    ((had)) || remember_package omdrop-bcm43602
  else
    v=$(pacman -Q omdrop-owl 2>/dev/null) || true          # also finds omdrop-owl-bin, which provides it
    if [[ -n $v && ( $v != "omdrop-owl-bin "* || $(vercmp "${v#* }" "$OWLY-1") -ge 0 ) ]]; then
      info "${v% *} is already installed."
      if [[ $(vercmp "${v#* }" "$OWLY-1") -lt 0 ]]; then warn "$v is older than Owly $OWLY. Update it from the AUR."; fi
      return 0
    fi
    have git || root pacman -S --needed --noconfirm git </dev/null
    git clone -q "$OWLY_AUR" "$WORK/aur" || die "Could not get omdrop-owl-bin from the AUR."
    git -C "$WORK/aur" checkout -q "$OWLY_AUR_COMMIT" || die "The AUR no longer has the version this installer expects."
    makepkg_in "$WORK/aur"
    [[ -n $v ]] || remember_package omdrop-owl-bin
  fi
}

# -------------------------------------------------------------- after the files

nm_conf() { cat "$NMCONF" 2>/dev/null || true; }

reload_services() {
  root systemctl daemon-reload
  root busctl call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ReloadConfig >/dev/null 2>&1 || true
  # An older Owly that is still running: D-Bus starts the new one when it is needed.
  if [[ $BACKEND == owly && ! -e /sys/class/net/awdl0 ]] && systemctl is-active --quiet owlyd; then root systemctl stop owlyd; fi
  # Only for our own change: this applies every other waiting change too, and can drop a connection.
  if ((NM)) && [[ $(nm_conf) != "$NMCONF_WAS" ]]; then root nmcli general reload conf >/dev/null || true; fi
  root udevadm control --reload 2>/dev/null || true
}

# As root: Owly's settings for this card. Leaves settings that are already there alone.
owly_settings() { # STATION UNTESTED
  local f=/etc/owly/radio.toml new=0
  # Still exactly as we wrote it, perhaps for another card: start again.
  if sha256sum -c --status "$STATE/radio.toml.sha256" 2>/dev/null; then rm -f "$f" "$STATE/radio.toml.sha256"; rmdir /etc/owly 2>/dev/null || true; fi
  [[ -n $1$2 ]] || return 0
  [[ -e $f ]] || new=1
  mkdir -p /etc/owly; touch "$f"
  if [[ -s $f && -n $(tail -c1 "$f") ]]; then echo >> "$f"; fi
  if [[ -n $1 ]] && ! grep -qE '^\s*station\s*=' "$f"; then echo "station = \"$1\"" >> "$f"; fi
  if [[ -n $2 ]] && ! grep -qE '^\s*allow_untested\s*=' "$f"; then echo "allow_untested = true" >> "$f"; fi
  if ((new)); then mkdir -p "$STATE"; sha256sum "$f" > "$STATE/radio.toml.sha256"; fi
}

# As root: let Apple devices reach the receiver, on AirDrop's own interface only.
open_firewall() {
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
    if ! ufw status | grep -q '8771.*awdl0'; then
      ufw allow in on awdl0 from fe80::/10 to fe80::/10 port 8771 proto tcp >/dev/null; echo ufw >> "$STATE/firewall"
    fi
  fi
  if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    if ! firewall-cmd --permanent --get-zones | tr ' ' '\n' | grep -qx airdrop; then
      firewall-cmd -q --permanent --new-zone=airdrop; echo firewalld >> "$STATE/firewall"
      firewall-cmd -q --permanent --zone=airdrop --add-interface=awdl0
      firewall-cmd -q --permanent --zone=airdrop --add-port=8771/tcp
      firewall-cmd -q --permanent --zone=airdrop --add-service=mdns
      firewall-cmd -q --reload
    fi
  fi
}

close_firewall() {
  [[ -f $STATE/firewall ]] || return 0
  if grep -qx ufw "$STATE/firewall" && command -v ufw >/dev/null 2>&1; then
    ufw delete allow in on awdl0 from fe80::/10 to fe80::/10 port 8771 proto tcp >/dev/null || true
  fi
  if grep -qx firewalld "$STATE/firewall" && command -v firewall-cmd >/dev/null 2>&1; then
    firewall-cmd -q --permanent --delete-zone=airdrop || true
    firewall-cmd -q --reload || true
  fi
}

ICON_DIR=${XDG_DATA_HOME:-$HOME/.local/share}/airdrop-linux/omarchy
LINK=${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/netmojo.omdrop      # Omdrop's widget in Omarchy's bar
UNIT=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/airdrop-receiver.service

set_up_user() {
  local first=0 dl f
  [[ -e $UNIT ]] || first=1
  mkdir -p "$HOME/Downloads"          # the receiver refuses to start without it
  if [[ -L $LINK && $(readlink "$LINK") == "$ICON_DIR" ]]; then ln -sfn /usr/share/omdrop "$LINK"; ICON=1; fi
  /usr/bin/omdrop setup </dev/null > "$WORK/setup.log" 2>&1 || { cat "$WORK/setup.log" >&2; die "omdrop setup failed."; }
  if grep -q 'previous Omdrop plugin' "$WORK/setup.log"; then warn "An older Omdrop plugin is still in use. To replace it, run this in a terminal: /usr/bin/omdrop setup"; fi
  if ((first)); then
    # A folder chosen before an uninstall: setting it again also gives the receiver access to it.
    dl=$(/usr/bin/omdrop dir 2>/dev/null || true)
    if [[ ! -d $dl || $dl == "$HOME/Downloads" ]]; then dl=$(xdg-user-dir DOWNLOAD 2>/dev/null || true); fi
    if [[ -d $dl && $dl != "$HOME" && $dl != "$HOME/Downloads" ]]; then /usr/bin/omdrop dir "$dl" >/dev/null || true; fi
    # Omdrop's default is to save whatever anyone nearby sends. Asking needs notifications with buttons.
    if have omarchy || notify-send --help 2>/dev/null | grep -q -- --action; then /usr/bin/omdrop receive-mode ask >/dev/null || true
    else ASKLESS=1; fi
  fi
  if ((ICON)) && have omarchy; then
    if [[ ! -e $LINK && ! -L $LINK || $(readlink "$LINK" 2>/dev/null) == /usr/share/omdrop ]]; then
      mkdir -p "$ICON_DIR"
      for f in /usr/share/omdrop/*; do ln -sfn "$f" "$ICON_DIR/${f##*/}"; done
      rm -f "$ICON_DIR/OmdropIcon.qml"; cp "$SRC/omarchy/OmdropIcon.qml" "$ICON_DIR/"
      ln -sfn "$ICON_DIR" "$LINK"
    else warn "The bar uses your own copy of Omdrop's plugin, so its icon was not changed."; fi
  fi
}

# ------------------------------------------------------------------- uninstall

# As root.
remove_files() {
  [[ -f $STATE/files ]] || return 0
  local f d
  while read -r f; do if [[ $f == /usr/* ]]; then rm -f "$f"; fi; done < "$STATE/files"
  # Directories that are now empty, and were only ours.
  for d in /usr/lib/omdrop /usr/lib/omdrop-core /usr/lib/omdrop-owl /usr/lib/owly /usr/libexec/owly \
    /usr/share/omdrop /usr/share/doc/owly /usr/share/licenses/{omdrop,owly,omdrop-owl,omdrop-bcm43602}; do
    if [[ -d $d ]]; then find "$d" -depth -type d -empty -delete; fi
  done
}

# As root.
forget() {
  if [[ -f $STATE/radio.toml.sha256 ]] && sha256sum -c --status "$STATE/radio.toml.sha256" 2>/dev/null; then
    rm -f /etc/owly/radio.toml; rmdir /etc/owly 2>/dev/null || true
  fi
  rm -rf "$STATE"
}

uninstall() {
  ((EUID)) || die "Run this as your normal user, not as root."
  [[ -d $STATE ]] || die "Nothing was installed by this installer on this computer."
  ask "Remove AirDrop for Linux?" || die "Nothing was removed."
  local pkgs=() p keep=0
  NMCONF_WAS=$(nm_conf)
  NM=0; if systemctl is-active --quiet NetworkManager; then NM=1; fi
  BACKEND=
  if [[ -x /usr/bin/omdrop ]]; then
    /usr/bin/omdrop off --force </dev/null >/dev/null 2>&1 || warn "AirDrop may still be on; a restart turns it off."
    if [[ ! -f $STATE/files ]] && ! grep -qx omdrop "$STATE/packages" 2>/dev/null; then keep=1; fi      # Omdrop was there before us
    if ((!keep)); then
      /usr/bin/omdrop links remove </dev/null >/dev/null 2>&1 || true
      systemctl --user stop airdrop-receiver.service 2>/dev/null || true
      rm -rf "$UNIT" "$UNIT.d"
      systemctl --user daemon-reload 2>/dev/null || true
    fi
  fi
  if systemctl is-active --quiet owlyd; then root systemctl stop owlyd; fi
  if [[ -L $LINK && $(readlink "$LINK") == "$ICON_DIR" ]]; then ln -sfn /usr/share/omdrop "$LINK"; fi
  if ((!keep)) && [[ -L $LINK && $(readlink "$LINK") == /usr/share/omdrop ]]; then
    omarchy plugin disable netmojo.omdrop </dev/null >/dev/null 2>&1 || true
    # Else a later install believes that the widget is still in the bar.
    sed -i '/^widget_added=/d' "${XDG_CONFIG_HOME:-$HOME/.config}/omdrop/settings" 2>/dev/null || true
    rm -f "$LINK"
  fi
  if [[ -f $ICON_DIR/OmdropIcon.qml ]]; then
    find "$ICON_DIR" -maxdepth 1 \( -type l -o -name OmdropIcon.qml \) -delete
    rmdir "$ICON_DIR" "${ICON_DIR%/*}" 2>/dev/null || true
  fi
  root_fn close_firewall
  if [[ -f $STATE/packages ]]; then
    while read -r p; do if pacman -Q "$p" >/dev/null 2>&1; then pkgs+=("$p"); fi; done < <(sort -u "$STATE/packages")
    if ((${#pkgs[@]})); then root pacman -R --noconfirm "${pkgs[@]}" </dev/null || die "pacman could not remove: ${pkgs[*]}"; fi
  fi
  root_fn remove_files
  root_fn forget
  reload_services
  step "Removed."
  info "Left in place: received files, your settings (~/.config/omdrop, ~/.config/airdrop), AirDrop's certificate (~/.omdrop), and helper programs."
}

# ------------------------------------------------------------------------ main

# Is there already a working backend that isn't one of ours? Then it stays.
existing_backend() {
  KEEP_BACKEND=0
  [[ -x $HOOKS/probe ]] || return 0
  local j; j=$("$HOOKS/probe" --json 2>/dev/null) || return 0
  case $j in *'"backend":"bcm43602"'* | *'"backend":"owl"'*) return 0 ;; esac
  if [[ $j =~ \"hooks\":\ *1 && $j =~ \"hardware\":\ *true ]]; then KEEP_BACKEND=1; fi
}

plan() {
  step "AirDrop for Linux $VERSION on $OS"
  if ((KEEP_BACKEND)); then info "Radio backend:  already installed, and it stays as it is"; return; fi
  [[ -n $IFACE ]] || die "No Wi-Fi card found. Plug in a USB Wi-Fi adapter that works, and run this again: $CARDS_HELP"
  info "Wi-Fi card:     $DRIVER $ID ($IFACE)"
  if [[ $STATUS == none ]]; then
    warn "$NOTE"
    die "This installer can't make AirDrop work on this card. A USB Wi-Fi adapter can: $CARDS_HELP"
  fi
  case $BACKEND in bcm43602) info "Radio backend:  omdrop-bcm43602 $VERSION" ;; owly) info "Radio backend:  Owly $OWLY" ;; esac
  info "Your Wi-Fi:     $WIFI"
  [[ -z $NOTE ]] || info "Note:           $NOTE"
  if [[ $DRIVER == iwlwifi ]]; then warn "Some Intel cards have frozen the computer when AirDrop starts (https://github.com/t4t5/owly/issues/123). Save your work before you first turn it on."; fi
  if ((!NM)); then
    [[ $BACKEND != bcm43602 ]] || die "This card's backend needs NetworkManager to manage Wi-Fi, and it isn't running."
    warn "NetworkManager isn't running. Wi-Fi may not reconnect by itself after AirDrop."
  fi
  if [[ $STATUS == broken ]]; then
    warn "This card is known not to work with AirDrop."
    ((UNTESTED)) || die "Use a USB Wi-Fi adapter that works ($CARDS_HELP), or add --try-untested to install anyway."
  elif [[ $STATUS == untested ]]; then
    warn "This card hasn't been shown to work reliably. Wi-Fi may drop until you restart."
    if ((!UNTESTED && !CHECK)); then
      ((!YES)) || die "Add --try-untested to install anyway."
      ask "Try it anyway?" || die "Nothing was installed."
    fi
  fi
}

finish() {
  local j; j=$(/usr/bin/omdrop doctor --json 2>/dev/null || true)
  echo
  if [[ $j =~ \"ready\":\ *true ]]; then step "AirDrop is installed and ready."
  else
    step "AirDrop is installed, but something is still missing:"
    /usr/bin/omdrop doctor 2>&1 | sed 's/^/    /' || true
  fi
  ((!ASKLESS)) || warn "Your system can't show Accept and Decline buttons, so files sent while AirDrop is on are saved without asking."
  if [[ $(printf '%s\n' 2.39 "$libc" | sort -V | head -1) != 2.39 ]]; then
    info "On $OS each omdrop command also prints a line about \"weak version GLIBC_2.39\". It is harmless."
  fi
  cat <<EOF

    ${B}Receive${N}   omdrop on                      visible to everyone nearby for 10 minutes
    ${B}Send${N}      omdrop send iPhone photo.jpg   part of the device's name is enough
    ${B}Nearby${N}    omdrop peers -n
    ${B}Off${N}       omdrop off

    On the iPhone: Settings > General > AirDrop > "Everyone for 10 Minutes", and keep it unlocked.
EOF
  if have omarchy; then info "It is also in the bar. If you don't see it, run: omarchy-restart-shell"; fi
}

main() {
  YES=0 CHECK=0 UNTESTED=0 ICON=0 ASKLESS=0
  local a remove=0 st='' un=''
  for a in "$@"; do
    case $a in
      --yes | -y) YES=1 ;; --check) CHECK=1 ;; --try-untested) UNTESTED=1 ;; --airdrop-icon) ICON=1 ;; --uninstall) remove=1 ;;
      --version) echo "$VERSION"; return ;;
      -h | --help) echo "options: --check --yes --try-untested --airdrop-icon --uninstall (see https://github.com/$REPO)"; return ;;
      *) die "Unknown option: $a" ;;
    esac
  done
  if ((remove)); then uninstall; return; fi

  check_system
  pick_card
  existing_backend
  plan
  if ((CHECK)); then info "Nothing was changed (--check)."; return 0; fi
  if [[ -e /sys/class/net/awdl0 ]]; then die "AirDrop is on right now. Turn it off first: omdrop off"; fi
  ask "Install it?" || die "Nothing was installed."

  WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
  NMCONF_WAS=$(nm_conf)
  install_tools
  source_dir
  if [[ $PM == pacman ]]; then install_arch
  else
    step "Downloading Omdrop and the radio backend"
    mkdir -p "$WORK/stage"
    if ((!KEEP_BACKEND)); then "stage_$BACKEND"; fi
    stage_omdrop
    root_fn place_files "$WORK/stage" || exit 1
  fi
  step "Setting it up"
  if [[ $BACKEND == owly ]] && ((!KEEP_BACKEND)); then
    if [[ $IFACE != "$FIRST" ]]; then st=$IFACE; fi
    if [[ $STATUS != tested ]]; then un=1; fi
    root_fn owly_settings "$st" "$un"
  fi
  reload_services
  root_fn open_firewall
  set_up_user
  finish
}

main "$@"
