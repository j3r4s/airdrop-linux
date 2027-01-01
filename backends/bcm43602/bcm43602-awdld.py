#!/usr/bin/env python3
"""AWDL for the BCM43602 on the stock brcmfmac driver and firmware.

The firmware has no AWDL, but it can join an ad-hoc cell, report every frame it
hears, and send action frames on request. So for the length of a session this:
  - joins an ad-hoc cell on one of AirDrop's channels;
  - writes AWDL's BSSID over the cell's random one in the chip's RAM, so data
    sent through the cell is AWDL data on the air;
  - sends AWDL action frames with the `actframe` command;
  - bridges all of it to awdl0.
When Wi-Fi is connected on one of AirDrop's channels, or can move to an access
point of the same network that is, the cell goes on a second interface and Wi-Fi
stays up. Otherwise the whole card is taken and Wi-Fi is off meanwhile.
`--release` gives the card back; nothing is permanent.
"""
import argparse, collections, ctypes, mmap, os, select, signal, socket, struct, subprocess, sys, time, zlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import awdl_engine as engine
import awdl_identity as ident
from brcm import Fw

BSSID, SNAP = engine.AWDL_BSSID, engine.AWDL_SNAP_HDR
CHANNELS = {6: (2437, {6}), 36: (5180, {36, 38}), 44: (5220, {44, 46})}   # frequency, peers' codes for it
CYCLE = 1.3                                         # a peer's 16-slot channel cycle is 1.05 s
AFTER, BEFORE = 4000, 12000                         # keep this far inside a peer's slot, in us: it may still be changing channel
SILENCE, STEP = .25, .01                            # knock after this long without an answer, this often, for one CYCLE
DISASSOC, GET_BSSID, SET_PROMISC, SET_MONITOR = 52, 23, 10, 108
SET_INFRA, SET_SSID, SET_CHANNEL = 20, 26, 30
CELL_IF = "awdlw0"


def say(*a): print(*a, file=sys.stderr, flush=True)
def sh(*a, ok=False):
    r = subprocess.run(a, capture_output=True, text=True, timeout=20)
    if r.returncode and not ok: say("$", *a, "->", r.returncode, (r.stderr or r.stdout).strip()[:200])
    return r


def card():
    """(interface, PCI path) of the BCM43602."""
    for n in sorted(set(os.listdir("/sys/class/net")) - {CELL_IF}):
        d = f"/sys/class/net/{n}/device"
        try:
            if open(d + "/vendor").read().strip() == "0x14e4" and open(d + "/device").read().strip() == "0x43ba" \
                    and os.path.basename(os.readlink(d + "/driver")) == "brcmfmac": return n, os.path.realpath(d)
        except OSError: pass
    return None, None


def reload_driver():
    sh("modprobe", "-r", "brcmfmac_wcc", ok=True); sh("modprobe", "-r", "brcmfmac"); sh("modprobe", "brcmfmac")


class Ram:
    """The chip's RAM through PCI BAR2. Every driver load rewrites it."""
    BASE, SIZE = 0x180000, 0xF0000
    def __init__(self, pci):
        fd = os.open(pci + "/resource2", os.O_RDWR | os.O_SYNC)
        self.m = mmap.mmap(fd, os.fstat(fd).st_size); os.close(fd)
        self.w = memoryview(self.m).cast("I")
    def dump(self): return struct.pack(f"<{self.SIZE // 4}I", *self.w[self.BASE // 4:(self.BASE + self.SIZE) // 4])
    def poke(self, off, data):
        a = self.BASE + off; lo = a & ~3; n = (a + len(data) + 3 & ~3) - lo
        b = bytearray(struct.pack(f"<{n // 4}I", *self.w[lo // 4:(lo + n) // 4])); b[a - lo:a - lo + len(data)] = data
        for k, v in enumerate(struct.unpack(f"<{n // 4}I", b)): self.w[lo // 4 + k] = v
    def word(self, a): return self.w[a // 4] if self.BASE <= a < self.BASE + self.SIZE and not a & 3 else None
    def replace(self, old, new):
        b, o, hits = self.dump(), -1, []
        while (o := b.find(old, o + 1)) >= 0: hits.append(o)
        if not 1 <= len(hits) <= 16: raise RuntimeError(f"cell address found {len(hits)} times in the chip's memory")
        for o in hits: self.poke(o, new)
        return len(hits)


class Card:
    def __init__(self, ch):
        self.ch = ch; self.ifname, self.pci = card()
        if not self.ifname: raise RuntimeError("no BCM43602 Wi-Fi card")
        self.stats = collections.Counter(); self.bcast = None; self.dwell = 20

    def iovar(self, n, v, fw=None):
        fw = fw or self.fw
        try: fw.set(n, struct.pack("<I", v)); return True
        except OSError: say(f"{n}={v}: firmware error {fw.err()}"); return False
    def ioctl(self, c, v, fw=None):
        fw = fw or self.fw
        try: fw.dcmd(c, v if isinstance(v, bytes) else struct.pack("<I", v), set_=True); return True
        except OSError: say(f"ioctl {c}: firmware error {fw.err()}"); return False
    def bssid(self):
        try: return self.cell.dcmd(GET_BSSID, size=8)[:6]
        except OSError: return None
    def listen(self):
        # Never promiscuous beside live Wi-Fi: the firmware then runs the access point's frames for other devices
        # through our own key's replay counters, and drops our real traffic as replays until Wi-Fi reconnects.
        self.iovar("mpc", 0, self.main); self.ioctl(SET_PROMISC, int(self.cell_if != CELL_IF), self.main)
        self.iovar("allmulti", 1, self.main); self.ioctl(SET_MONITOR, 3, self.main)

    def wifi_channel(self):
        """(MHz as text or "", AirDrop channel or None) of the live Wi-Fi connection."""
        link = sh("iw", "dev", self.ifname, "link", ok=True).stdout
        f = link.split("freq:")[1].split()[0] if "freq:" in link else ""
        return f, next((c for c, (mhz, _) in CHANNELS.items() if f and int(float(f)) == mhz), None)

    def steer(self):
        """Move Wi-Fi to the same network's strongest access point on an AirDrop channel, for this connection only."""
        i = self.ifname; uuid = sh("nmcli", "-g", "GENERAL.CON-UUID", "device", "show", i, ok=True).stdout.strip()
        rows = [l.replace("\\:", "\0").split(":", 4) for l in sh("nmcli", "-t", "-f", "ACTIVE,BSSID,FREQ,SIGNAL,SSID", "device", "wifi", "list", "ifname", i, ok=True).stdout.splitlines()]
        rows = [r for r in rows if len(r) == 5]; ssid = next((r[4] for r in rows if r[0] == "yes"), None)
        mhz = {str(m) for m, _ in CHANNELS.values()}
        best = max((r for r in rows if ssid and r[4] == ssid and r[2].split()[0] in mhz and int(r[3]) >= 35), key=lambda r: int(r[3]), default=None)
        if not uuid or not best: return False
        say(f"moving Wi-Fi to its access point on {best[2]}")
        return sh("nmcli", "--wait", "12", "connection", "up", "uuid", uuid, "ifname", i, "ap", best[1].replace("\0", ":")).returncode == 0

    def share(self):
        """Put the cell on a second interface beside the live Wi-Fi connection. False if that can't be done."""
        i = self.ifname; f, ch = self.wifi_channel()
        if f and not ch and self.steer(): f, ch = self.wifi_channel()
        if not ch: say(f"Wi-Fi is on {f or 'no'} MHz, not an AirDrop channel; taking the whole card"); return False
        self.main = Fw(i); spec = self.main.get("chanspec", size=4)[:2]
        if not os.path.exists(f"/sys/class/net/{CELL_IF}") and \
                sh("iw", "dev", i, "interface", "add", CELL_IF, "type", "__p2pcl").returncode: return False
        sh("nmcli", "device", "set", CELL_IF, "managed", "no", ok=True)
        with open(f"/proc/sys/net/ipv6/conf/{CELL_IF}/disable_ipv6", "w") as x: x.write("1")
        sh("ip", "link", "set", CELL_IF, "up"); self.fw = self.cell = Fw(CELL_IF); self.ch = ch
        self.iovar("roam_off", 1, self.main)
        self.ioctl(SET_INFRA, 0); self.iovar("wsec", 0); self.iovar("wpa_auth", 0); self.ioctl(SET_CHANNEL, ch)
        self.ioctl(SET_SSID, struct.pack("<I", 4) + b"awdl".ljust(32, b"\0") + BSSID + b"\0\0" + struct.pack("<I", 1) + spec + b"\0\0")
        for _ in range(30):
            time.sleep(.1)
            if self.bssid(): break
        time.sleep(.3); got = self.fw.get("chanspec", size=4)[:2]
        say(f"shared: channel {ch}, chanspec wanted {spec.hex()} got {got.hex()}, cell {(self.bssid() or b'').hex(':')}, carrier", open(f"/sys/class/net/{CELL_IF}/carrier").read().strip())
        if not self.bssid() or got[0] not in (spec[0], ch): self.unshare(); return False
        self.cell_if = CELL_IF; return True

    def unshare(self):
        """Close the cell but leave its interface: the firmware hangs when that is deleted."""
        self.ioctl(DISASSOC, 0, Fw(CELL_IF)); time.sleep(.2); sh("ip", "link", "set", CELL_IF, "down")
        self.iovar("roam_off", 0, self.main)

    def take(self):
        if ident.knob("bcm43602-share", "1") == "1" and self.share(): pass
        else: self.exclusive()
        self.finish()

    def exclusive(self):
        if os.path.exists(f"/sys/class/net/{CELL_IF}"):      # left by a shared session; ad-hoc is refused beside it
            reload_driver()
            for _ in range(60):
                time.sleep(.1); self.ifname, self.pci = card()
                if self.ifname: break
            else: raise RuntimeError("the Wi-Fi card did not come back")
            time.sleep(1)
        i = self.ifname
        sh("nmcli", "device", "set", i, "managed", "no")
        for _ in range(40):                       # wpa_supplicant lets go
            if "ssid" not in sh("iw", "dev", i, "info").stdout: break
            time.sleep(.1)
        # Ad-hoc is refused beside a P2P device. wpa_supplicant makes a new one next time.
        phy = os.path.basename(os.path.realpath(f"/sys/class/net/{i}/phy80211"))[3:]
        cur = wdev = None
        for l in sh("iw", "dev").stdout.splitlines():
            t = l.split()
            if l.startswith("phy#"): cur = l[4:].strip()
            elif t[:1] == ["wdev"]: wdev = t[1]
            elif t[:2] == ["type", "P2P-device"] and cur == phy: sh("iw", "wdev", wdev, "del")
        sh("ip", "link", "set", i, "down")
        if sh("iw", "dev", i, "set", "type", "ibss").returncode: raise RuntimeError("the card refused ad-hoc mode")
        with open(f"/proc/sys/net/ipv6/conf/{i}/disable_ipv6", "w") as f: f.write("1")
        sh("ip", "link", "set", i, "up")
        self.fw = self.main = self.cell = Fw(i); self.cell_if = i
        self.listen()
        sh("iw", "dev", i, "ibss", "join", "awdl", str(CHANNELS[self.ch][0]), "NOHT", "fixed-freq", "00:25:00:ff:94:73")
        for _ in range(40):
            time.sleep(.1)
            if self.bssid(): break
        time.sleep(.3)

    def finish(self):
        self.ram = Ram(self.pci); i = self.cell_if
        with open(f"/sys/class/net/{i}/address") as f: self.mac = bytes.fromhex(f.read().strip().replace(":", ""))
        self.keep(); self.listen()
        if self.bssid() != BSSID: raise RuntimeError("the card did not take AirDrop's network address")
        self.tx = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, 0); self.tx.bind((i, 0))
        self.rx = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3))
        # Only frames in AWDL's cell: raw 802.11 with its BSSID, or 802.3 with Apple's SNAP header.
        prog = [(0x20, 0, 0, 16), (0x15, 0, 2, 0x002500FF), (0x28, 0, 0, 20), (0x15, 2, 0, 0x9473),
                (0x20, 0, 0, 14), (0x15, 0, 1, 0xAAAA0300), (6, 0, 0, 0x40000), (6, 0, 0, 0)]
        self._prog = ctypes.create_string_buffer(b"".join(struct.pack("HBBI", *p) for p in prog))
        self.rx.setsockopt(socket.SOL_SOCKET, 26, struct.pack("HL", len(prog), ctypes.addressof(self._prog)))
        self.rx.setsockopt(socket.SOL_SOCKET, 33, 16 << 20); self.rx.setsockopt(socket.SOL_SOCKET, 35, 1); self.rx.setblocking(False)   # every interface; the filter picks ours

    def fix_band(self):
        """Beside Wi-Fi the cell's broadcast station record says 2.4 GHz, and on 5 GHz the firmware then drops
        all multicast as "not associated". Correct it. True if multicast can be sent."""
        if self.cell_if != CELL_IF or self.ch < 15: return True
        w, base = self.ram.word, self.ram.BASE
        if not self.bcast:
            b = self.ram.dump(); o = b.find(BSSID + self.mac)          # in the cell's record, at 0xd8
            cfg = base + o - 0xD8; rec = w(cfg + 0x40) if o >= 0xD8 else None     # its 5 GHz broadcast station
            if not rec or w(rec) is None or w(rec + 0x10) != cfg or w(rec + 0x14) != 0xFFFFFFFF or w(rec + 0x34) not in (0, 1): return False
            self.bcast = cfg, rec
        cfg, rec = self.bcast
        if w(rec + 0x10) != cfg or w(rec + 0x14) != 0xFFFFFFFF or w(rec + 0x34) not in (0, 1): self.bcast = None; return False
        if w(rec + 0x34) == 0: self.ram.poke(rec + 0x34 - base, struct.pack("<I", 1)); say("broadcast record set to 5 GHz")
        return True

    def keep(self):
        """The cell must carry AWDL's address; the firmware picks a random one."""
        cur = self.bssid()
        if cur and any(cur) and cur != BSSID: say(f"cell address set in {self.ram.replace(cur, BSSID)} places")
        self.multicast = self.fix_band()
        return cur is not None

    def send(self, pkt):
        """One of the engine's radiotap + 802.11 frames, by whichever way the firmware allows."""
        f = pkt[struct.unpack_from("<H", pkt, 2)[0]:]; body = f[24:]
        try:
            if f[0] == 0xD0:
                self.fw.set("actframe", struct.pack("<II", self.ch, self.dwell) + f[16:22] + b"\0\0" + f[4:10]
                            + struct.pack("<HI", len(body), 0x4157) + body.ljust(1800, b"\0")); self.stats["tx action"] += 1
            else: self.tx.send(f[4:10] + self.mac + struct.pack("!H", len(body)) + body); self.stats["tx data"] += 1
        except OSError as e: self.stats[f"tx error {e.errno}"] += 1


def wants_answer(pkt):
    """Not a bare TCP acknowledgement or reset, nor an ICMPv6 reply: nobody answers those."""
    b = pkt[struct.unpack_from("<H", pkt, 2)[0] + 24:]
    if b[14:16] != b"\x86\xdd" or len(b) < 76: return len(b) >= 57 and b[22] == 58 and b[56] in (128, 135)
    if b[22] == 6: return bool(b[69] & 3) or struct.unpack_from("!H", b, 20)[0] > (b[68] >> 4) * 4
    return b[22] != 58 or b[56] in (128, 135)


class Daemon(engine.AwdlSoftMacDaemon):
    def __init__(self, card, tun, **kw):
        super().__init__(**kw); self.card, self.tun = card, tun
        self.active_chan = card.ch; self.raw_sock = card; self.seen = collections.deque(maxlen=512); self.late_us = 0; self.clock = {}; self.unanswered = {}; self.next_knock = 0; self.stats = card.stats

    def on_channel_slots(self, seq):
        codes = CHANNELS[self.active_chan][1]
        return {k for k in range(16) if len(seq) >= 2 * k + 2 and seq[2 * k + 1] in codes}

    def build_chanseq_legacy(self):
        """Our channel in every slot, as a 20 MHz channel, which is what the cell is. Announced any wider, a phone
        first tries wide transmissions, never gets the card's go-ahead for them, and seems dead for up to a minute."""
        ch = self.active_chan
        return bytes([15, 1, 0, 3, 255, 255]) + bytes([0x2B if ch <= 14 else 0x1B, ch]) * 16

    def build_chanseq_opclass(self):
        ch = self.active_chan                                # operating classes 81 and 115: 20 MHz
        return bytes([15, 3, 0, 3, 255, 255]) + bytes([ch, 81 if ch <= 14 else 115]) * 16

    def sync(self, src, body):
        """Each peer's own clock, from the arrival of its frames. The engine follows one device's clock for
        everybody, and then misses the slots of a peer that is not in step with that device."""
        at = self.now_us() - self.late_us; self.handle_rx_action(src, -50, body)
        pr = self.peers.get(src.hex(":"), {})
        if "tx_down_tu" in pr: self.clock[src] = at - (64 - min(64, pr["tx_down_tu"]) << 10), pr["aw_counter"] >> 2

    def slot(self, peer, us):
        t0, n = self.clock[peer]; return n + (us - t0 >> 16) & 15

    def peer_on_channel(self, dst, us):
        """In one of the peer's slots, and not at its edge."""
        slots = self.peer_slots.get(dst)
        return slots is None or dst not in self.clock or {self.slot(dst, us - AFTER), self.slot(dst, us + BEFORE)} <= slots

    def skew(self):
        """How far each peer's cycle is from the one the engine follows, in ms."""
        cyc = lambda t0, n: (self.now_us() - t0 + (n << 16)) % (1 << 20)
        ref = cyc(self.t0_us, self.sync_aw_base >> 2); return {p.hex(":"): ((cyc(*c) - ref + (1 << 19)) % (1 << 20) - (1 << 19)) // 1000 for p, c in self.clock.items()}

    def flush(self):
        now, us = time.monotonic(), self.now_us()
        for dst, q in list(self.tx_queue.items()):
            if q and (self.peer_on_channel(dst, us) or now - q[0][0] > CYCLE):
                for _, f in q:
                    self.card.send(f)
                    if wants_answer(f): self.unanswered[dst] = self.unanswered.get(dst, (now,))[0], f
                q.clear()
            if not q: del self.tx_queue[dst]

    def knock(self, now):
        """A link with little traffic goes deaf now and then, for up to a minute: the phone gets single packets
        but answers none. Many packets in a row wake it within about 0.2 s, so repeat the newest one."""
        if now < self.next_knock: return
        self.next_knock = now + STEP
        for dst, (since, f) in list(self.unanswered.items()):
            if now - since > SILENCE + CYCLE: del self.unanswered[dst]; self.stats["knocks unanswered"] += 1
            elif now - since > SILENCE: self.card.send(f); self.stats["tx knock"] += 1

    def queue(self, dst, frame):
        q = self.tx_queue.setdefault(dst, []); q.append((time.monotonic(), frame)); del q[:-256]

    def from_awdl0(self):
        while True:
            try: eth = os.read(self.tun, 4096)
            except BlockingIOError: return
            w = self.wrap_data_frame(eth)
            if not w: continue
            if not w[1]: self.queue(eth[:6], w[0])
            elif self.peer_slots:                 # multicast: once in each peer's slot
                # If the firmware won't send multicast, each peer gets its own copy, addressed to it.
                n = struct.unpack_from("<H", w[0], 2)[0] + 4
                for p in list(self.peer_slots)[:16]: self.queue(p, w[0][:n] + p + w[0][n + 6:] if not self.card.multicast else w[0])
            else: self.card.send(w[0])

    def deliver(self, dst, src, body):
        if body[:10] != SNAP or len(body) < 16 or src == self.self_mac or not (dst == self.self_mac or dst[0] & 1): return
        # The firmware can hand up both the raw frame and its own 802.3 copy of it.
        key = (src, body[10:12], body[14:16], zlib.crc32(body[16:]))
        if key in self.seen: return
        self.unanswered.pop(src, None); self.seen.append(key); self.stats["rx data"] += 1; self.pin_neighbor(src)
        try: os.write(self.tun, dst + src + body[14:])
        except OSError: self.stats["awdl0 write error"] += 1

    def from_card(self, p):
        if p[16:22] != BSSID or p[14:24] == SNAP:
            if p[14:24] == SNAP: self.deliver(p[:6], p[6:12], p[14:14 + struct.unpack_from("!H", p, 12)[0]])
            return
        if zlib.crc32(p[:-4]) != struct.unpack("<I", p[-4:])[0]: return
        p = p[:-4]; src = p[10:16]
        if src == self.self_mac: return
        if p[0] == 0xD0:
            if p[24:29] == b"\x7f\x00\x17\xf2\x08": self.stats["rx action"] += 1; self.sync(src, p[24:])
        elif p[0] & 0x4C == 8 and not p[1] & 3:
            o, amsdu = 24, False
            if p[0] & 0x80: amsdu = bool(p[24] & 0x80); o = 30 if p[1] & 0x80 else 26
            b, q = p[o:], 0
            if not amsdu: return self.deliver(p[4:10], src, b)
            while q + 14 <= len(b):
                n = struct.unpack_from("!H", b, q + 12)[0]
                self.deliver(b[q:q + 6], b[q + 6:q + 12], b[q + 14:q + 14 + n]); q += 14 + n; q += -q % 4

    def run(self):
        signal.signal(signal.SIGTERM, lambda *_: setattr(self, "running", False))
        signal.signal(signal.SIGINT, lambda *_: setattr(self, "running", False))
        next_af = 0; next_check = time.monotonic() + 5; lost = checks = 0
        while self.running:
            now = time.monotonic()
            if now >= next_af:
                self.card.send(self.build_action_frame(3 if self.af_tick % 2 else 0)); self.af_tick += 1; next_af = now + .112
            if now >= next_check:
                next_check = now + 5; checks += 1
                if self.heartbeat_stale(): say("no heartbeat; exiting"); return 0
                lost = 0 if self.card.keep() else lost + 1
                if lost >= 3: say("the card left AirDrop's cell"); return 1
                for m, pr in list(self.peers.items()):
                    if time.time() - pr["last_seen"] > 30: del self.peers[m]; b = bytes.fromhex(m.replace(":", "")); self.peer_slots.pop(b, None); self.clock.pop(b, None)
                self.write_peers_files()
                if checks % 3 == 0: say("stats", dict(self.stats), "peers", {m: sorted(self.peer_slots.get(bytes.fromhex(m.replace(":", "")), ())) for m in self.peers}, "skew ms", self.skew())
            self.flush(); self.knock(now)
            r = select.select([self.tun, self.card.rx], [], [], .002 if self.tx_queue else STEP if self.unanswered else max(.001, min(.05, next_af - time.monotonic())))[0]
            if self.tun in r: self.from_awdl0()
            if self.card.rx in r:
                for _ in range(256):
                    try: p, anc, _, a = self.card.rx.recvmsg(65536, 64)
                    except OSError: break
                    self.late_us = max(0, int((time.time() - sum(x * y for x, y in zip(struct.unpack("qq", anc[0][2][:16]), (1, 1e-9)))) * 1e6)) if anc else 0
                    # Nothing from another network: it would reach awdl0 as if it came by AirDrop.
                    if a[2] == 4 or a[0] not in (self.card.ifname, self.card.cell_if) or len(p) < 29: continue
                    try: self.from_card(p)
                    except (struct.error, IndexError): self.stats["malformed"] += 1
        return 0


def release():
    """Give the card back to NetworkManager. Safe to run at any time."""
    i, _ = card()
    if not i: return 0
    c = Card(6); c.fw = c.main = Fw(i)
    if os.path.exists(f"/sys/class/net/{CELL_IF}"):
        c.ioctl(SET_MONITOR, 0); c.ioctl(SET_PROMISC, 0); c.iovar("allmulti", 0); c.iovar("mpc", 1); c.unshare()
        try: c.main.get("ver", size=128)
        except OSError:
            say("the Wi-Fi firmware stopped answering; reloading its driver")
            reload_driver()
        return 0
    if "type IBSS" in sh("iw", "dev", i, "info").stdout:
        c.ioctl(SET_MONITOR, 0); c.ioctl(SET_PROMISC, 0); c.iovar("allmulti", 0); c.iovar("mpc", 1)
        sh("iw", "dev", i, "ibss", "leave", ok=True)
        sh("ip", "link", "set", i, "down"); sh("iw", "dev", i, "set", "type", "managed")
        with open(f"/proc/sys/net/ipv6/conf/{i}/disable_ipv6", "w") as f: f.write("0")
        sh("ip", "link", "set", i, "up")
    sh("nmcli", "device", "set", i, "managed", "yes")
    return 0


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--run-dir", default="/run/awdl-discoverable"); ap.add_argument("--heartbeat")
    ap.add_argument("--port", type=int, default=8771); ap.add_argument("--flags", type=int, default=137); ap.add_argument("--release", action="store_true")
    a = ap.parse_args()
    if a.release: return release()
    ch = int(ident.knob("bcm43602-channel", "6"))
    c = Card(ch if ch in CHANNELS else 6); c.take()
    tun = engine.open_tap("awdl0"); mac = c.mac.hex(":")
    for k, v in (("accept_ra", 0), ("addr_gen_mode", 0), ("accept_dad", 0)):
        with open(f"/proc/sys/net/ipv6/conf/awdl0/{k}", "w") as f: f.write(str(v))
    sh("ip", "link", "set", "awdl0", "address", mac, "mtu", "1450", "up")
    d = Daemon(c, tun, awdl_if="awdl0", run_dir=a.run_dir, port=a.port, adv_flags=a.flags)
    d.heartbeat, d.heartbeat_timeout = a.heartbeat, 60.0
    d.put_file("bcm43602.ready", b"1\n"); say(f"AWDL up on channel {c.ch}")
    return d.run()


if __name__ == "__main__":
    try: sys.exit(main())
    except RuntimeError as e: say(f"AirDrop's radio could not start: {e}."); sys.exit(1)
