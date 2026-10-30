import importlib.util
from pathlib import Path
import unittest

path = Path(__file__).resolve().parents[1] / "tools/verify-firmware-backlight.py"
spec = importlib.util.spec_from_file_location("firmware_backlight", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def disasm(middle, extra=""):
    return ("400e1d50 <probe_backlight_target>:\n"
            "400e1d50: 004136 entry a1, 32\n" + middle + "\n" + extra +
            "400e1d56: f01d retw.n\n\n")


class LinkedPolicyTests(unittest.TestCase):
    def test_fixed_literal_and_immediate(self):
        for text in ("400e1d53: bc3821 l32r a2, 400d0e4c <literal> (a28 <constant>)",
                     "400e1d53: 000022 movi a2, 0xa28",
                     "400e1d53: 000022 movi a2, 2600"):
            module.verify(disasm(text))

    def test_wrong_voltage_zero_and_runtime_branch_rejected(self):
        for body in (disasm("400e1d53: 000022 movi a2, 2400"),
                     disasm("400e1d53: 000022 movi a2, 0"),
                     disasm("400e1d53: bc3821 l32r a2, 400d0e4c <literal> (a28 <constant>)",
                            "400e1d54: 002416 beqz a4, 400e1d56\n"),
                     "", disasm("400e1d53: 000022 l32i a2, a3, 0")):
            with self.assertRaises(ValueError):
                module.verify(body)


if __name__ == "__main__":
    unittest.main()
