#!/usr/bin/env python3
"""Decode a 20-byte ProbeStatus notification copied from a BLE client."""
import argparse
import json
import struct

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("hex", help="20 bytes in hexadecimal; spaces/colons are accepted")
args = parser.parse_args()
try:
    data = bytes.fromhex(args.hex.replace("0x", "").replace(":", " ").replace(",", " "))
except ValueError as exc:
    parser.error(str(exc))
if len(data) != 20:
    parser.error(f"expected 20 bytes, got {len(data)}")
version, source, service, audio, flags, command, ack, seq, underruns, peak, heap = struct.unpack("<6BHIIHH", data)
print(json.dumps({
    "protocol": version,
    "source": {0: "mute", 1: "onboard mic", 2: "1kHz tone"}.get(source, source),
    "hfp_service": {0: "disconnected", 1: "connecting", 2: "connected", 3: "SLC ready", 4: "disconnecting"}.get(service, service),
    "hfp_audio": {0: "off", 1: "connecting", 2: "CVSD / PCM 8kHz", 3: "mSBC / PCM 16kHz"}.get(audio, audio),
    "ble_connected": bool(flags & 1), "ble_encrypted": bool(flags & 2),
    "notify_enabled": bool(flags & 4), "pairing_window": bool(flags & 8),
    "pdm_active": bool(flags & 16), "tone_only_profile": bool(flags & 32),
    "joyc_mux_profile": bool(flags & 64), "joy_fault": bool(flags & 128),
    "last_command": command,
    "ack_count": ack, "sequence": seq, "underrun_frames": underruns,
    "mic_peak": peak, "free_heap_kib": heap,
}, ensure_ascii=False, indent=2))
