#!/usr/bin/env python3
"""Reject a linked ESP32 image containing a stale timed backlight policy.

The pinned SDK builds the fixed-voltage function as entry/load/return. An old
object can be newer than source copied from an archive; source-only host tests
cannot detect it. This checks the ELF actually used for the flash image.
"""
import argparse
import re
import subprocess
import sys


def verify(disassembly, expected=2600):
    marker = re.search(r"^[0-9a-f]+ <probe_backlight_target>:\s*$", disassembly, re.M)
    if not marker:
        raise ValueError("linked backlight policy symbol missing")
    body = disassembly[marker.end():].split("\n\n", 1)[0]
    instructions = []
    for line in body.splitlines():
        match = re.match(r"\s*[0-9a-f]+:\s+[0-9a-f]+\s+(\S+)\s*(.*)", line)
        if match:
            instructions.append(match.groups())
    if len(instructions) != 3 or instructions[0][0] != "entry" or instructions[-1][0] not in ("retw", "retw.n"):
        raise ValueError("linked policy is not constant; stale idle/dimming object or unexpected code")
    opcode, operands = instructions[1]
    if not re.match(r"a2,\s*", operands):
        raise ValueError("linked policy does not return a constant in a2")
    if opcode in ("movi", "movi.n"):
        value = int(operands.split(",", 1)[1].strip(), 0)
    elif opcode == "l32r":
        literal = re.search(r"\(([0-9a-f]+)(?:\s|\))", operands)
        if not literal:
            raise ValueError("cannot verify linked policy literal")
        value = int(literal.group(1), 16)
    else:
        raise ValueError("unexpected instruction in fixed backlight policy")
    if value != expected:
        raise ValueError(f"linked policy returns {value}mV; expected {expected}mV")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--objdump", required=True)
    parser.add_argument("elf")
    args = parser.parse_args()
    result = subprocess.run([args.objdump, "-d", "--disassemble=probe_backlight_target", args.elf],
                            check=True, capture_output=True, text=True)
    try:
        verify(result.stdout)
    except ValueError as error:
        print(f"ERROR: {error}. Rebuild in a fresh build directory before flashing.", file=sys.stderr)
        return 1
    print("PASS: linked firmware backlight policy is fixed at 2600mV; no timed dim/off branch")
    return 0


if __name__ == "__main__":
    sys.exit(main())
