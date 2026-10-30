#!/usr/bin/env python3
"""Compare device snapshot cadence and independent Mac delegate arrival cadence.

No absolute one-way latency is inferred from unsynchronized clocks, and this is
not direct Bridge or cursor instrumentation. Supports legacy and current JSONL.
"""
import argparse
import json
import statistics
from pathlib import Path


def moving(row):
    flags = row['flags']
    if not flags & 1 or flags & (8 | 16):
        return False
    stick = abs(row['x']) > 10 or abs(row['y']) > 10
    fine = flags & 2 and not flags & 32 and (abs(row.get('gx', 0)) > 20 or abs(row.get('gy', 0)) > 20)
    return bool(stick or fine)


def summarize(rows):
    frames = [r for r in rows if 'device_ms' in r and 'boot' in r
              and (r.get('event') == 'input' or not isinstance(r.get('event'), str))]
    pairs, stops = [], []
    reordered = duplicates = 0
    for a, b in zip(frames, frames[1:]):
        if a['boot'] != b['boot']:
            continue
        device = (b['device_ms'] - a['device_ms']) & 0xffffffff
        if device > 0x80000000:
            reordered += 1
            continue
        if device == 0:
            duplicates += 1
            continue
        host = (b.get('received_us', b['host_us']) - a.get('received_us', a['host_us'])) / 1000
        pair = dict(host_ms=host, device_ms=device, gap_growth_ms=host-device,
                    from_device_ms=a['device_ms'], to_device_ms=b['device_ms'])
        # Exclude separated motion episodes, reboot, wrap reordering and idle.
        if device <= 250 and moving(a) and moving(b):
            pairs.append(pair)
        if device <= 250 and moving(a) and not moving(b):
            stops.append(pair)

    def stats(values):
        return dict(count=len(values), median=statistics.median(values) if values else None,
                    max=max(values) if values else None)

    watches = [r for r in rows if r.get('event') == 'watch' and 'queue_gap_us' in r]
    pointers = [r for r in rows if r.get('event') == 'pointer']
    main_gaps = [r for r in rows if r.get('event') == 'main-gap']
    bridge_watches = [r for r in rows if r.get('event') == 'watch' and 'watch_gap_peak_us' in r]
    return dict(
        scope=next((r['scope'] for r in rows if r.get('event') == 'start' and 'scope' in r),
                   'Independent observer arrival, not air time, Bridge callback or actual cursor pauses; extra observer changes setup'),
        frames=len(frames), moving_frames=sum(moving(r) for r in frames),
        boots=sorted(set(r['boot'] for r in frames)), reordered=reordered, duplicates=duplicates,
        adjacent_moving_pairs=len(pairs), host_gap_ms=stats([r['host_ms'] for r in pairs]),
        device_gap_ms=stats([r['device_ms'] for r in pairs]),
        host_gaps_over_180ms=sum(r['host_ms'] > 180 for r in pairs),
        bursts_under_10ms_after_device_80ms=sum(r['host_ms'] < 10 and r['device_ms'] >= 80 for r in pairs),
        moving_pair_span_ms=sum(r['device_ms'] for r in pairs),
        worst=sorted(pairs, key=lambda r:r['host_ms'], reverse=True)[:8],
        release_pairs=stops,
        observer_watch_queue_gap_ms=stats([r['queue_gap_us']/1000 for r in watches]),
        observer_main_default_age_ms=stats([r['main_default_age_us']/1000 for r in watches]),
        observer_main_common_age_ms=stats([r['main_common_age_us']/1000 for r in watches]),
        bridge_pointer_rows=len(pointers),
        bridge_stale_pointer_ticks=sum(r.get('reason') == 'stale-or-missing' and 'device_ms' in r
                                       and r.get('input_age_ms', 0) >= 180 for r in pointers),
        bridge_missing_frame_pointer_ticks=sum(r.get('reason') == 'stale-or-missing' and 'device_ms' not in r for r in pointers),
        bridge_move_call_ticks=sum(r.get('reason') == 'move-call' for r in pointers),
        bridge_pointer_tick_gap_ms=stats([r['tick_gap_us']/1000 for r in pointers]),
        bridge_move_call_cost_ms=stats([r['output_cost_us']/1000 for r in pointers if r.get('reason') == 'move-call']),
        bridge_background_observed_main_gap_ms=stats([r['gap_us']/1000 for r in main_gaps]),
        bridge_watch_queue_peak_ms=stats([r['watch_gap_peak_us']/1000 for r in bridge_watches]),
        events=[r for r in rows if r.get('event') in ['start','finish','connect','disconnect','notify','central']],
    )


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('trace', type=Path)
    args = parser.parse_args()
    with args.trace.open() as stream:
        rows = [json.loads(line) for line in stream if line.strip()]
    print(json.dumps(summarize(rows), ensure_ascii=False, indent=2))
