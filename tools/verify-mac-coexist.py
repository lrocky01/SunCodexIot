#!/usr/bin/env python3
"""Real Mac/board test. Requires paired HFP SLC; never changes audio defaults.

For hfp-first/both, select TONE over UART before starting this tool.
Uses the existing CoreBluetooth probe and FFmpeg AVFoundation input explicitly.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import threading
import time


ROOT = Path(__file__).resolve().parent.parent
STATUS = re.compile(r"seq=(\d+) source=(\w+) HFP=(\d+) audio=(\S+) flags=0x([0-9a-f]+) ack=(\d+)")


def verify(order, output, seconds, ble_binary):
    output.mkdir(mode=0o700)
    started = time.monotonic()
    rows, events = [], []
    audio = ble = None
    audio_log = None
    guard = threading.Lock()
    failure = None

    def event(name):
        item = {"seconds": round(time.monotonic() - started, 3), "event": name}
        events.append(item)
        (output / "events.json").write_text(json.dumps(events, indent=2) + "\n")
        print(order, item, flush=True)

    def read_ble():
        with (output / "ble.log").open("w") as log:
            for line in ble.stdout:
                log.write(line)
                log.flush()
                match = STATUS.search(line)
                if match:
                    seq, source, hfp, codec, flags, ack = match.groups()
                    with guard:
                        rows.append({"seconds": time.monotonic() - started,
                                     "seq": int(seq), "source": source, "hfp": int(hfp),
                                     "codec": codec, "flags": int(flags, 16), "ack": int(ack)})

    def latest():
        with guard:
            return dict(rows[-1]) if rows else None

    def check():
        if ble is not None and ble.poll() is not None:
            raise RuntimeError(f"BLE client exited unexpectedly: {ble.returncode}; inspect ble.log")
        if audio is not None and audio.poll() is not None:
            raise RuntimeError(f"Audio capture exited unexpectedly: {audio.returncode}")

    def wait_for(predicate, timeout, label):
        deadline = time.monotonic() + timeout
        while not predicate():
            check()
            if time.monotonic() >= deadline:
                raise RuntimeError("Timed out: " + label)
            time.sleep(0.1)

    def command(value):
        check()
        ble.stdin.write(value + "\n")
        ble.stdin.flush()
        event("BLE " + value)

    def start_audio(name):
        nonlocal audio, audio_log
        progress = output / (name + "-progress.log")
        audio_log = (output / (name + "-capture.log")).open("w")
        audio = subprocess.Popen([
            "/opt/homebrew/bin/ffmpeg", "-hide_banner", "-n", "-f", "avfoundation",
            "-i", ":StickC-Codex-Probe", "-t", str(seconds + 120),
            "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
            "-progress", str(progress), "-nostats", str(output / (name + ".wav")),
        ], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=audio_log, text=True)
        event("start audio " + name)
        def ready():
            if not progress.exists():
                return False
            values = re.findall(r"out_time_us=(\d+)", progress.read_text())
            return bool(values and int(values[-1]) >= 500000)
        wait_for(ready, 20, "native audio input delivering PCM")

    def stop_audio():
        nonlocal audio, audio_log
        if audio is None:
            return
        if audio.poll() is None:
            audio.stdin.write("q\n")
            audio.stdin.flush()
            try:
                audio.wait(timeout=10)
            except subprocess.TimeoutExpired:
                audio.terminate()
                audio.wait(timeout=10)
        result = audio.returncode
        audio = None
        audio_log.close()
        audio_log = None
        event("stop audio")
        if result != 0:
            raise RuntimeError(f"Audio capture failed: {result}")

    def observe(duration, switches=False):
        begin = time.monotonic()
        muted = restored = False
        next_report = 0
        while time.monotonic() - begin < duration:
            check()
            row = latest()
            if row is None or row["hfp"] != 3 or row["codec"] != "mSBC/16k" or row["flags"] & 7 != 7:
                raise RuntimeError(f"Concurrent audio/encrypted BLE lost: {row}")
            if time.monotonic() - started - row["seconds"] > 4:
                raise RuntimeError("No BLE status for over 4 seconds")
            elapsed = time.monotonic() - begin
            if switches and elapsed >= 30 and not muted:
                command("mute")
                muted = True
            if switches and elapsed >= 37 and not restored:
                command("tone")
                restored = True
            if elapsed >= next_report:
                event(f"observe {int(elapsed)}/{duration}s seq={row['seq']} ack={row['ack']}")
                next_report += 30
            time.sleep(0.1)

    try:
        if order == "hfp-first":
            start_audio("main")
        ble = subprocess.Popen([str(ble_binary), "--seconds", str(seconds + 120)],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True, bufsize=1)
        reader = threading.Thread(target=read_ble, daemon=True)
        reader.start()
        event("start BLE")
        wait_for(lambda: latest() is not None, 30, "first BLE notification")
        baseline = latest()["ack"]
        wait_for(lambda: latest()["ack"] - baseline >= 10, 20, "ten initial PING acknowledgements")
        if order == "ble-first":
            command("tone")
            start_audio("main")
        wait_for(lambda: latest()["codec"] == "mSBC/16k", 10, "SCO visible through BLE")
        event("begin concurrent observation")
        observe(seconds, switches=True)
        stop_audio()
        wait_for(lambda: latest()["codec"] == "no-audio", 15, "SCO closed while BLE stays connected")
        event("BLE survived SCO close")
        start_audio("reopen")
        wait_for(lambda: latest()["codec"] == "mSBC/16k", 10, "SCO reopened")
        command("ping")
        observe(15)
        stop_audio()
        wait_for(lambda: latest()["codec"] == "no-audio", 15, "second SCO close")
        command("quit")
        ble.wait(timeout=10)
        reader.join(timeout=3)
        if ble.returncode != 0:
            raise RuntimeError(f"BLE exit code {ble.returncode}")
    except Exception as exc:
        failure = str(exc)
        event("FAIL: " + failure)
    finally:
        if audio is not None:
            try:
                stop_audio()
            except Exception as exc:
                failure = failure or str(exc)
        if ble is not None and ble.poll() is None:
            try:
                ble.stdin.write("mute\nquit\n")
                ble.stdin.flush()
                ble.wait(timeout=5)
            except (BrokenPipeError, subprocess.TimeoutExpired):
                ble.terminate()
                ble.wait(timeout=5)

    with guard:
        snapshot = list(rows)
    gaps = sum(b["seq"] != a["seq"] + 1 for a, b in zip(snapshot, snapshot[1:]))
    failure = failure or ("BLE sequence gaps" if gaps else None)
    result = {"order": order, "passed_link_checks": failure is None, "failure": failure,
              "observation_seconds": seconds, "notifications": len(snapshot), "sequence_gaps": gaps,
              "first_seq": snapshot[0]["seq"] if snapshot else None,
              "last_seq": snapshot[-1]["seq"] if snapshot else None,
              "elapsed_seconds": round(time.monotonic() - started, 3)}
    (output / "status.json").write_text(json.dumps(snapshot, indent=2) + "\n")
    (output / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result), flush=True)
    return result["passed_link_checks"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--order", choices=["hfp-first", "ble-first", "both"], default="both")
    parser.add_argument("--seconds", type=int, default=300)
    parser.add_argument("--output", type=Path, required=True, help="New private results directory")
    parser.add_argument("--ble", type=Path, default=ROOT / "firmware/hfp-ble-probe/build/mac/mac-ble-probe")
    args = parser.parse_args()
    if not 15 <= args.seconds <= 3000:
        parser.error("--seconds must be 15..3000")
    args.output.mkdir(mode=0o700)
    orders = ["hfp-first", "ble-first"] if args.order == "both" else [args.order]
    for value in orders:
        if not verify(value, args.output / value, args.seconds, args.ble.resolve()):
            raise SystemExit(1)
