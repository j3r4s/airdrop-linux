# AirDrop for Linux

Send files to and receive files from nearby iPhones, iPads and Macs with AirDrop. Nothing needs to be installed on them.

```bash
curl -fsSL https://raw.githubusercontent.com/j3r4s/airdrop-linux/main/install.sh | bash
```

The installer finds your Wi-Fi card, says which radio software it will use and what happens to your Wi-Fi meanwhile, and asks before it installs anything. To see that without installing:

```bash
curl -fsSL https://raw.githubusercontent.com/j3r4s/airdrop-linux/main/install.sh | bash -s -- --check
```

## Use it

```bash
omdrop on                      # visible to everyone nearby for 10 minutes
omdrop send iPhone photo.jpg   # send; part of the device's name is enough
omdrop peers -n                # who is nearby
omdrop off
```

On the iPhone, set Settings > General > AirDrop to **Everyone for 10 Minutes** and keep it unlocked. Received files go to your Downloads folder. On a new installation you are asked before a file is saved, if your `notify-send` can show buttons (not on Ubuntu 22.04). Otherwise files from anyone nearby are saved while AirDrop is on; `omdrop receive-mode` shows which applies. Sending to an iPhone needs Bluetooth on your computer, which wakes the phone.

On [Omarchy](https://omarchy.org) there is also a panel in the bar. On other desktops it is the `omdrop` command.

## What you need

- A 64-bit Intel or AMD computer with systemd, and glibc 2.34 or newer: Ubuntu 22.04, Debian 12, Fedora, openSUSE Tumbleweed, Arch, or anything newer or based on them.
- A Wi-Fi card from the list below.

Not supported: NixOS and systems with a read-only `/usr` (Silverblue, SteamOS), Alpine, distributions without systemd, and ARM computers. The installer says so and changes nothing.

## Wi-Fi cards

**AirDrop can't work on every Wi-Fi card.** It uses Apple's own radio protocol (AWDL), and some cards or their drivers can't send or hear it. If yours can't, a USB adapter with one of the chips below can do it instead.

| Card | Works? | Your Wi-Fi while AirDrop is on |
|---|---|---|
| Broadcom BCM43602 (2015-2017 MacBooks) | Yes | Stays on if it uses channel 6, 36 or 44, else off |
| MediaTek MT7925 | Yes | Stays on. AirDrop works **only** while it is on channel 6, 44 or 149 |
| Realtek RTL8851BE, RTL8852AE, RTL8852BE, RTL8852CE | Yes | Stays on. AirDrop works **only** while it is on channel 6, 44 or 149 |
| Atheros AR9287 and other `ath9k` cards | Yes | Stays on. AirDrop works **only** while it is on channel 6 |
| Intel AX211 (`8086:51f0`) | Yes, slow | Stays on |
| Intel 9260, 9560, AX200, AX201, AX210, AX211, BE200, BE (Panther Lake) | Yes, slow. [A few have frozen the computer](https://github.com/t4t5/owly/issues/123) | Off |
| Realtek RTL8822BE, RTL8922AE | Yes | Off |
| USB: MediaTek MT7612U, Realtek RTL8812BU | Yes | Off on the card that is used |
| USB: Atheros AR9271 (`ath9k_htc`) | Has worked; the installer asks first | Stays on. AirDrop works **only** while it is on channel 6 |
| USB: Realtek RTL8188FTV, RTL8852BU | Has worked; the installer asks first | Off |
| Intel 8265, MediaTek MT7921 and MT7922 | Unreliable; the installer asks first | Off |
| Any other card | Nobody has reported yet; the installer offers to try | |
| Intel 7265, 3168, 8260; MediaTek MT7927; Realtek RTL8821CE, RTL8821AU; Qualcomm WCN6855, WCN7850 | No | |
| Other Broadcom cards | No, but some Macs have [their own project](https://github.com/netmojo-systems/omdrop-plugin#requirements) | |

`lspci -nn | grep -i net` or `lsusb` shows your card. Everything but the first row comes from [Owly's hardware reports](https://github.com/t4t5/owly#supported-hardware), not from tests in this project.

## What is tested

- **The BCM43602 driver** on one computer, a 2015 MacBook Pro (MacBookPro12,1) with Omarchy, sending to and receiving from an iPhone. It works around a fault where the phone stops answering for up to a minute; the cause isn't known. Whole transfers worked both ways before that workaround was added; since then only the connection has been measured.
- **Installing, reinstalling and removing** on every change, on Ubuntu 22.04 and 24.04, Debian 12 and 13, Fedora, openSUSE Tumbleweed and Arch. Those machines have no Wi-Fi card, so this shows that the programs start there, not that files arrive.
- **Turning AirDrop on and off** with Linux's simulated Wi-Fi card.

If it works or fails on your computer, please [open an issue](https://github.com/j3r4s/airdrop-linux/issues) with your card and the output of `omdrop doctor`.

## Update and remove

Run the install command again to update. To remove it:

```bash
curl -fsSL https://raw.githubusercontent.com/j3r4s/airdrop-linux/main/install.sh | bash -s -- --uninstall
```

Received files, your settings, AirDrop's certificate (`~/.omdrop`) and helper programs stay.

## What it does to your system

- Installs [Omdrop](https://github.com/netmojo-systems/omdrop-plugin) 1.0.2, which does AirDrop itself, and a radio backend: [Owly](https://github.com/t4t5/owly) 0.5.0, or this project's own for the BCM43602. Both downloads are checked against checksums in the installer; this project's own files come from its release on GitHub. On Arch they are normal pacman packages; elsewhere the files are listed in `/var/lib/airdrop-linux/files`.
- Installs helper programs that are missing (such as `zstd`, `bluez` and `libnotify`) with your package manager.
- Opens TCP port 8771 (with firewalld also mDNS) on `awdl0`, AirDrop's own network interface, if ufw or firewalld is running. With another firewall, do that yourself.
- Adds a user service for receiving, which runs only while AirDrop is on, and a root helper for the radio, which your desktop session may start without a password. Owly also has a system service, which starts when it is asked for.
- On some cards, writes `/etc/owly/radio.toml`.
- Changes no kernel module or firmware file. On the BCM43602 the running firmware's memory is changed until the driver is loaded again.

**While it is on, this computer is visible to everyone nearby. Without a firewall, other programs on it that accept network connections, such as an SSH server, can be reached by people nearby too.** firewalld prevents that, and so does ufw, except for ports you have opened in it.

## Options

After `bash -s --`, or `./install.sh` in a checkout:

| | |
|---|---|
| `--check` | Say what would happen, and change nothing |
| `--yes` | Don't ask |
| `--try-untested` | Install on a card that is untested or known not to work |
| `--airdrop-icon` | Omarchy: show rings in the bar instead of Omdrop's icon |
| `--uninstall` | Remove Omdrop and the radio backend |

## Credits and licence

The hard parts are other people's work: Omdrop and omdrop-awdl by Brent Kearney, Owly by T4T5, and omdrop-bcm4360 by Dash Shi, whose AWDL code the BCM43602 backend runs on. See [NOTICE](NOTICE). How that backend works is in [docs/bcm43602.md](docs/bcm43602.md).

GPL-2.0-only. Not affiliated with Apple; AirDrop is a trademark of Apple Inc.
