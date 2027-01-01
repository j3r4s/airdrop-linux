"""Parts of the BCM43602 daemon that need no card."""
import importlib.util, os, struct, unittest

PATH = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "backends/bcm43602/bcm43602-awdld.py")
spec = importlib.util.spec_from_file_location("awdld", PATH)
awdld = importlib.util.module_from_spec(spec); spec.loader.exec_module(awdld)


def frame(proto, payload):
    """radiotap + 802.11 header + Apple's SNAP header + IPv6, as the engine builds them."""
    ip = struct.pack("!IHBB", 6 << 28, len(payload), proto, 64) + b"\xfe\x80" + b"\0" * 30
    return struct.pack("<BBHI", 0, 0, 8, 0) + b"\x08" + b"\0" * 23 + awdld.SNAP + b"\0" * 4 + b"\x86\xdd" + ip + payload


def tcp(flags, data=b""):
    return frame(6, struct.pack("!HHIIBBHHH", 1, 2, 0, 0, 5 << 4, flags, 0, 0, 0) + data)


class WantsAnswer(unittest.TestCase):
    def test_tcp(self):
        self.assertTrue(awdld.wants_answer(tcp(0x02)))            # SYN
        self.assertTrue(awdld.wants_answer(tcp(0x11)))            # FIN
        self.assertTrue(awdld.wants_answer(tcp(0x18, b"data")))
        self.assertFalse(awdld.wants_answer(tcp(0x10)))           # a bare acknowledgement
        self.assertFalse(awdld.wants_answer(tcp(0x14)))           # a reset

    def test_icmpv6(self):
        for kind, want in ((128, True), (135, True), (129, False), (136, False)):
            self.assertEqual(awdld.wants_answer(frame(58, bytes([kind]) + b"\0" * 23)), want, kind)


if __name__ == "__main__":
    unittest.main()
