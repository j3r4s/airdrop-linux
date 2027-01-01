"""Talk to brcmfmac's firmware through the driver's own nl80211 vendor command."""
import errno, os, socket, struct

GET_VAR, SET_VAR = 262, 263
DATA_ATTR = 2
_A_IFINDEX, _A_VID, _A_VSUB, _A_VDATA = 3, 195, 196, 197


def attr(t, d):
    return struct.pack("<HH", len(d) + 4, t) + d + b"\0" * (-len(d) % 4)


def attrs(b):
    o = 0
    while o + 4 <= len(b):
        n, t = struct.unpack_from("<HH", b, o)
        if n < 4:
            return
        yield t & 0x3FFF, b[o + 4:o + n]
        o += (n + 3) & ~3


class Nl80211:
    def __init__(self):
        self.s = socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, 16)
        self.s.bind((0, 0))
        self.s.settimeout(5)
        self.seq = 0
        self.fam = 16
        for d in self.req(3, attr(2, b"nl80211\0"), version=1):
            a = dict(attrs(d))
            if 1 in a:
                self.fam = struct.unpack("<H", a[1])[0]
        assert self.fam != 16, "nl80211 not found"

    def req(self, cmd, payload, version=0):
        self.seq += 1
        body = struct.pack("<BBH", cmd, version, 0) + payload
        self.s.send(struct.pack("<IHHII", 16 + len(body), self.fam, 5, self.seq, 0) + body)
        out = []
        while True:
            buf, o = self.s.recv(65536), 0
            while o + 16 <= len(buf):
                n, t, _, seq, _ = struct.unpack_from("<IHHII", buf, o)
                if n < 16:
                    break
                m = buf[o + 16:o + n]
                o += (n + 3) & ~3
                if seq != self.seq:
                    continue
                if t == 2:
                    e = -struct.unpack_from("<i", m)[0]
                    if e:
                        raise OSError(e, os.strerror(e))
                    return out
                out.append(m[4:])


class Fw:
    def __init__(self, ifname):
        self.nl = Nl80211()
        self.ifindex = socket.if_nametoindex(ifname)

    def dcmd(self, cmd, data=b"", size=0, set_=False):
        n = len(data) if set_ else max(size, len(data))
        hdr = struct.pack("<IiIII", cmd, n, 20, int(set_), 0)
        r = self.nl.req(103, attr(_A_IFINDEX, struct.pack("<I", self.ifindex))
                        + attr(_A_VID, struct.pack("<I", 0x001018))
                        + attr(_A_VSUB, struct.pack("<I", 1)) + attr(_A_VDATA, hdr + data))
        out = b""
        for m in r:
            for t, v in attrs(m):
                if t == _A_VDATA:
                    out += b"".join(x for k, x in attrs(v) if k == DATA_ATTR)
        return out

    def get(self, name, params=b"", size=256):
        return self.dcmd(GET_VAR, name.encode() + b"\0" + params, size)

    def set(self, name, data):
        return self.dcmd(SET_VAR, name.encode() + b"\0" + data, set_=True)

    def err(self):
        """The firmware's own code for the last failure; -23 is 'no such command'."""
        try:
            return struct.unpack_from("<i", self.get("bcmerror", size=16))[0]
        except OSError as e:
            return f"errno {e.errno}"
