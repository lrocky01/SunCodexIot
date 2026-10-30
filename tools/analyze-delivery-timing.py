#!/usr/bin/env python3
"""Offline queue-age evidence from existing Bridge traces; never touches a device.

Clock offsets are unknown. We bound the *increase* over an earlier observation,
allowing a declared device/host clock-rate difference and timestamp quantization.
A zero lower bound is NOT proof of fresh input or zero transport latency.
"""
import argparse
import importlib.util
import json
from pathlib import Path

_spec = importlib.util.spec_from_file_location('input_trace', Path(__file__).with_name('analyze-input-trace.py'))
_trace = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_trace)


def analyze(rows, drift_ppm=1000, quantization_us=2000, serial_producer=False):
    if (not isinstance(drift_ppm, int) or not isinstance(quantization_us, int) or
            not 0 <= drift_ppm <= 1000000 or quantization_us < 0):
        raise ValueError('Nonnegative clock bounds required; drift must be <=1000000ppm')
    states, latest, frames = {}, {}, []
    late_inputs = accepted_late = late_moves = moves = unmatched = rejected = 0
    max_extra = 0
    handoff_bounds = []
    worst_pair = None
    for row in rows:
        event = row.get('event')
        is_input = ('device_ms' in row and 'boot' in row and
                    (event == 'input' or not isinstance(event, str)))
        if is_input:
            boot, raw = row['boot'], row['device_ms']
            host = row.get('received_us', row['host_us'])
            state = states.get(boot)
            if state is None:
                state = dict(raw=raw, unwrapped=raw, low=None, host=host)
                states[boot] = state
            else:
                delta = (raw-state['raw']) & 0xffffffff
                if delta > 0x80000000 or host < state['host']:
                    rejected += 1
                    continue
                state['raw'] = raw
                state['unwrapped'] += delta
                state['host'] = host
            # If h = offset + slope*d + delay and slope <=1+drift, then
            # h_i-h_j-(1+drift)*(d_i-d_j) <= delay_i-delay_j.
            # Taking the minimum prior adjusted clock gives the strongest causal
            # bound. Integer arithmetic rounds down, never inflating the bound.
            adjusted = host*1000000-state['unwrapped']*1000*(1000000+drift_ppm)
            state['low'] = adjusted if state['low'] is None else min(state['low'], adjusted)
            lower = max(0, (adjusted-state['low'])//1000000-quantization_us)
            max_extra = max(max_extra, lower)
            late_inputs += lower >= 180000
            accepted = row.get('accepted', True)
            accepted_late += accepted and lower >= 180000
            if accepted:
                latest[boot, raw] = host, lower
            current = dict(row, received_us=host, extra_lower_bound_us=lower,
                           unwrapped_ms=state['unwrapped'])
            if frames:
                previous = frames[-1]
                device_gap = state['unwrapped']-previous['unwrapped_ms']
                if serial_producer and previous['boot'] == boot and device_gap > 0:
                    # Source-specific proof: this firmware's sole producer
                    # generates the next snapshot only after returning from the
                    # preceding synchronous copy/queue API call. Thus handoff_i
                    # precedes creation_(i+1). No actual API timestamps are claimed.
                    duration_upper = (device_gap*1000*(1000000+drift_ppm)+999999)//1000000
                    bound = max(0, previous['extra_lower_bound_us']-duration_upper-quantization_us)
                    handoff_bounds.append(bound)
                if (previous['boot'] == boot and 0 < device_gap <= 250 and
                        _trace.moving(previous) and _trace.moving(current)):
                    gap = host-previous['received_us']
                    if worst_pair is None or gap > worst_pair[0]:
                        worst_pair = gap, len(frames)
            frames.append(current)
        elif event == 'pointer' and row.get('reason') == 'move-call':
            moves += 1
            match = latest.get((row.get('boot'), row.get('device_ms')))
            if match is None:
                unmatched += 1
                continue
            received, lower = match
            # Time since callback also ages the same source snapshot, even when
            # the application's arrival-based freshness timer still permits it.
            late_moves += lower+max(0, row['host_us']-received) >= 180000

    burst = None
    if worst_pair:
        gap, index = worst_pair
        first = frames[index]
        group = []
        for item in frames[index:]:
            if item['boot'] != first['boot'] or item['received_us']-first['received_us'] > 100000:
                break
            group.append(item)
        burst = dict(preceding_arrival_gap_ms=gap/1000, packets=len(group),
                     source_span_ms=group[-1]['unwrapped_ms']-first['unwrapped_ms'],
                     arrival_span_ms=(group[-1]['received_us']-first['received_us'])/1000,
                     late_lower_bound_packets=sum(r['extra_lower_bound_us'] >= 180000 for r in group),
                     accepted_packets=sum(r.get('accepted', True) for r in group),
                     first_device_ms=first['device_ms'],
                     first_received_us=first['received_us'])
    return dict(
        scope='Conditional lower bound on added residence delay, not clock-synchronized one-way latency or RF queue location',
        assumptions=dict(max_relative_clock_drift_ppm=drift_ppm, timestamp_tolerance_us=quantization_us,
                         source_timestamp='device snapshot, not measured GATT submission',
                         serial_producer_without_history_buffer=serial_producer),
        input_frames=len(frames), reordered_or_host_time_reversed_frames=rejected,
        max_added_delay_lower_bound_ms=max_extra/1000,
        inputs_with_lower_bound_at_least_180ms=late_inputs,
        accepted_inputs_with_lower_bound_at_least_180ms=accepted_late,
        move_calls=moves, unmatched_move_calls=unmatched,
        move_calls_using_snapshot_lower_bound_at_least_180ms=late_moves,
        post_producer_handoff=(dict(
            bounded_adjacent_pairs=len(handoff_bounds),
            max_delay_lower_bound_ms=max(handoff_bounds, default=0)/1000,
            packets_with_lower_bound_at_least_180ms=sum(v >= 180000 for v in handoff_bounds),
            scope='Conditional source-code inference: API copies/enqueues before sole producer generates next snapshot. Not measured API completion, radio ACK or RF-only latency.')
            if serial_producer else None),
        worst_gap_followed_by_100ms_arrival_window=burst,
        limitation='Zero bound cannot establish freshness; model clock bound is assumed, not hardware calibrated. Move-call is not observed OS cursor motion.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('trace', type=Path)
    parser.add_argument('--drift-ppm', type=int, default=1000)
    parser.add_argument('--serial-producer', action='store_true',
                        help='Enable source-specific handoff bound only after verifying one producer and no application history queue')
    args = parser.parse_args()
    with args.trace.open() as stream:
        rows = [json.loads(line) for line in stream if line.strip()]
    print(json.dumps(analyze(rows, drift_ppm=args.drift_ppm, serial_producer=args.serial_producer), indent=2))
