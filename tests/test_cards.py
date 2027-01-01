"""install.sh's card list must say what Owly's own driver table says."""
import os, re, subprocess, tomllib, unittest, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "install.sh")
VERSION = re.search(r"^OWLY=(\S+)", open(SCRIPT).read(), re.M)[1]
TABLE = f"https://raw.githubusercontent.com/t4t5/owly/v{VERSION}/crates/owly-radio/drivers.toml"
WIFI = {"shared": "stays connected. AirDrop only", "concurrent": "stays connected\n"}


def check(driver, device="ffff:ffff"):
    r = subprocess.run(["bash", SCRIPT, "--check"], capture_output=True, text=True,
                       env={**os.environ, "AIRDROP_LINUX_CARD": f"wlan0 {driver} {device}"})
    return r.stdout + r.stderr


class Cards(unittest.TestCase):
    def agree(self, out, entry, name):
        status = "broken" if "known not to work" in out else "untested" if "hasn't been shown" in out else "tested"
        self.assertEqual(status, entry["status"], name)
        self.assertIn("Owly", out, name)
        if status == "tested":
            self.assertIn(WIFI.get(entry["mode"], "disconnects"), out, name)

    def test_owlys_table(self):
        with urllib.request.urlopen(TABLE, timeout=30) as f:
            table = tomllib.loads(f.read().decode())
        for driver, entry in table["drivers"].items():
            self.agree(check("some_driver" if driver == "*" else driver), entry, driver)
        for device, entry in table["devices"].items():
            self.agree(check("iwlwifi" if device.startswith("8086") else "mt7925e", device), entry, device)

    def test_no_backend(self):
        for card in (("wl", "14e4:43a0"), ("brcmfmac", "14e4:4464"), ("brcmfmac", "02d0:a9a6")):
            self.assertIn("can't make AirDrop work on this card", check(*card))

    def test_bcm43602(self):
        self.assertIn("omdrop-bcm43602", check("brcmfmac", "14e4:43ba"))

    def test_best_card_wins(self):
        out = subprocess.run(["bash", SCRIPT, "--check"], capture_output=True, text=True, env={
            **os.environ, "AIRDROP_LINUX_CARD": "wlan0 ath11k_pci 17cb:1103\nwlan1 mt76x2u 0e8d:7612"}).stdout
        self.assertIn("(wlan1)", out)


if __name__ == "__main__":
    unittest.main()
