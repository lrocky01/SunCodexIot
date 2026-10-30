#!/usr/bin/env python3
"""Summarize stable, battery-only ADC samples from mac-power-probe JSONL."""
import argparse
import json
import statistics
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('input', type=Path)
parser.add_argument('--cpu', type=int, required=True)
parser.add_argument('--backlight', type=int, required=True)
parser.add_argument('--min-uptime-ms', type=int, default=190000)
parser.add_argument('--settle-ms', type=int, default=20000)
args = parser.parse_args()
rows = [json.loads(s) for s in args.input.read_text().splitlines() if s.strip()]
battery = [r for r in rows if r.get('valid') and not r['external_power'] and not r['charging']]
if not battery:
    raise SystemExit('No valid battery-only samples')
first = min(r['sample_ms'] for r in battery)
# A brightness/PTT/link transition may be newer than the cached 5-second ADC
# reading. Require a fresh continuous matching segment, not isolated dim samples.
selected = {}
matching_since = None
for r in rows:
    if 'sample_ms' not in r:
        continue
    match = (r.get('valid') and not r['external_power'] and not r['charging']
             and r['cpu_mhz'] == args.cpu and r['backlight_mv'] == args.backlight
             and r['hfp'] == 3 and r['ble_flags'] & 7 == 7 and r['source'] == 0 and r['ptt'] == 0)
    if not match:
        matching_since = None
        continue
    if matching_since is None or r['sample_ms'] < matching_since:
        matching_since = r['sample_ms']
    if r['sample_ms'] >= max(first + args.settle_ms, args.min_uptime_ms, matching_since + args.settle_ms + 5000):
        selected[r['sample_ms']] = r
values = sorted(selected.values(), key=lambda r: r['sample_ms'])
if len(values) < 2:
    raise SystemExit('Need at least two stable samples')
ma = [r['discharge_ma'] for r in values]
report = {'input': str(args.input), 'cpu_mhz': args.cpu, 'backlight_mv': args.backlight,
          'sample_count': len(values), 'first_at': values[0]['at'], 'last_at': values[-1]['at'],
          'span_seconds': (values[-1]['sample_ms'] - values[0]['sample_ms']) / 1000,
          'mean_ma': statistics.mean(ma), 'median_ma': statistics.median(ma),
          'mean_mv': statistics.mean(r['vbat_mv'] for r in values),
          'mean_mw': statistics.mean(r['vbat_mv'] * r['discharge_ma'] / 1000 for r in values),
          'min_ma': min(ma), 'max_ma': max(ma),
          'vbat_min_mv': min(r['vbat_mv'] for r in values),
          'vbat_max_mv': max(r['vbat_mv'] for r in values),
          'scope': 'AXP192 battery-rail ADC; not a calibrated external ammeter or full runtime test',
          'filters': 'valid, external power/charge off, HFP3, BLE encrypted/subscribed, mute, PTT0; deduplicated sample_ms; continuous matching mode for settle+5s ADC age; boot notice excluded'}
print(json.dumps(report, ensure_ascii=False, indent=2))
