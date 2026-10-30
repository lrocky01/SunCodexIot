#!/usr/bin/env python3
"""Offline PacketLogger ACL/ATT -> existing Bridge diagnostic alignment.

Never connects to Bluetooth or changes the app/device. PacketLogger timestamps
are host trace timestamps, not RF airtime. PacketLogger record layout checked
against Wireshark wiretap/packetlogger.c (length excludes its own four bytes).
"""
import argparse
from collections import Counter, defaultdict
from decimal import Decimal
import json
from pathlib import Path
import struct


def records(path):
    """Yield (record index, Unix microseconds, type, bytes), failing on truncation."""
    with Path(path).open('rb') as source:
        endian = None
        index = 0
        while True:
            header = source.read(12)
            if not header:
                return
            if len(header) != 12:
                raise ValueError('Truncated PacketLogger header')
            if endian is None:
                choices = [order for order in ('>', '<')
                           if 8 <= struct.unpack(order+'III', header)[0] < 65536
                           and struct.unpack(order+'III', header)[2] < 1000000]
                if len(choices) != 1:
                    raise ValueError('Unrecognized or ambiguous PacketLogger byte order')
                endian = choices[0]
            length, seconds, micros = struct.unpack(endian+'III', header)
            if not 8 <= length < 65536 or micros >= 1000000:
                raise ValueError('Invalid PacketLogger length/timestamp')
            data = source.read(length-8)
            if len(data) != length-8:
                raise ValueError('Truncated PacketLogger record')
            index += 1
            if not data:
                continue
            yield index, seconds*1000000+micros, data[0], data[1:]


def fingerprint(row):
    return tuple(row[k] for k in ('boot', 'device_ms', 'flags', 'action', 'x', 'y', 'gx', 'gy'))


def decode_frame(data):
    if len(data) != 20 or data[0] not in (1, 3) or data[1] & 128 or data[2] > 3:
        return None
    boot, event_id, uptime = struct.unpack_from('<III', data, 4)
    x, y, gx, gy = struct.unpack_from('bbbb', data, 16)
    return dict(boot=boot, device_ms=uptime, flags=data[1], action=data[2],
                x=x, y=y, gx=gx, gy=gy, event_id=event_id, version=data[0])


def notifications(path):
    """Reassemble inbound ACL fixed ATT CID 4; retain last-fragment timestamp."""
    partial = {}
    controller = 0
    counts = Counter()
    frames = []
    for index, timestamp, kind, data in records(path):
        counts['records'] += 1
        if kind == 0xfe:  # New controller: handles may be reused.
            controller += 1
            partial.clear()
        if kind == 1 and len(data) >= 6 and data[0] == 5:  # Disconnection complete.
            handle = struct.unpack_from('<H', data, 3)[0] & 0xfff
            partial.pop(handle, None)
        if kind != 3:  # Only received ACL, never SCO/audio or outbound writes.
            continue
        counts['received_acl'] += 1
        if len(data) < 4:
            raise ValueError('Short HCI ACL header')
        bits, size = struct.unpack_from('<HH', data)
        if len(data)-4 != size:
            raise ValueError('Truncated HCI ACL payload')
        handle, boundary = bits & 0xfff, (bits >> 12) & 3
        payload = data[4:]
        if boundary in (0, 2):
            if handle in partial:
                counts['unfinished_replaced'] += 1
            if len(payload) < 4:
                raise ValueError('Short L2CAP header')
            expected, cid = struct.unpack_from('<HH', payload)
            partial[handle] = [expected, cid, bytearray(payload[4:]), timestamp]
        elif boundary == 1:
            if handle not in partial:
                counts['orphan_continuation'] += 1
                continue
            partial[handle][2].extend(payload)
        else:
            counts['unsupported_boundary'] += 1
            continue
        expected, cid, value, first_timestamp = partial[handle]
        if len(value) > expected:
            raise ValueError('L2CAP size mismatch')
        if len(value) < expected:
            continue
        del partial[handle]
        if cid != 4 or len(value) != 23 or value[0] != 0x1b:
            continue
        frame = decode_frame(value[3:])
        if frame is not None:
            frames.append(dict(frame, hci_wall_us=timestamp,
                               hci_first_fragment_us=first_timestamp, record=index,
                               controller=controller, connection_handle=handle,
                               att_handle=struct.unpack_from('<H', value, 1)[0]))
    counts['unfinished_at_eof'] = len(partial)
    return frames, dict(counts)


def read_bridge(path):
    rows = [json.loads(line, parse_float=Decimal)
            for line in Path(path).read_text().splitlines() if line.strip()]
    starts = [r for r in rows if r.get('event') == 'start']
    ends = [r for r in rows if r.get('event') == 'finish']
    if len(starts) != 1 or len(ends) != 1:
        raise ValueError('A complete single-session Bridge capture is required')
    start, end = starts[0], ends[0]
    if end.get('overwritten_records', 0):
        raise ValueError('Bridge ring overwrote records; repeat a shorter capture')
    offset = lambda r: int(r['wall_time']*1000000)-r['host_us']
    start_offset, end_offset = offset(start), offset(end)
    difference = abs(end_offset-start_offset)
    if difference > 20000:
        raise ValueError('Wall/uptime clock changed >20ms (sleep/clock step); cannot align safely')
    inputs = [r for r in rows if r.get('event') == 'input']
    # Include endpoint disagreement rather than hiding it in an inferred fit.
    return inputs, (start_offset+end_offset)//2, difference


def align(frames, inputs, clock_offset, clock_difference):
    by_hci, by_callback = defaultdict(list), defaultdict(list)
    for frame in frames:
        by_hci[fingerprint(frame)].append(frame)
    for row in inputs:
        by_callback[fingerprint(row)].append(row)
    matches, ambiguous = [], 0
    for key, callbacks in by_callback.items():
        packets = by_hci.get(key, [])
        if not packets:
            continue
        if len(packets) != 1 or len(callbacks) != 1:
            ambiguous += len(callbacks)
            continue
        hci, callback = packets[0], callbacks[0]
        wall = callback.get('received_us', callback['host_us'])+clock_offset
        matches.append(dict(hci, callback_wall_us=wall,
                            delivery_us=wall-hci['hci_wall_us'],
                            accepted=callback.get('accepted', True)))
    matches.sort(key=lambda r: r['callback_wall_us'])
    routes = {(r['controller'], r['connection_handle'], r['att_handle']) for r in matches}
    if len(routes) > 1:
        raise ValueError('Multiple matching controller/connection/ATT routes; select one explicitly')
    for previous, current in zip(matches, matches[1:]):
        current['hci_gap_us'] = current['hci_wall_us']-previous['hci_wall_us']
        current['callback_gap_us'] = current['callback_wall_us']-previous['callback_wall_us']
        current['delivery_change_us'] = current['delivery_us']-previous['delivery_us']
    delays = sorted(r['delivery_us'] for r in matches)
    return dict(matched=len(matches), unmatched_callbacks=len(inputs)-len(matches)-ambiguous,
                ambiguous_callbacks=ambiguous, clock_endpoint_difference_us=clock_difference,
                route=list(next(iter(routes))) if routes else None,
                delivery_us=dict(min=min(delays), max=max(delays), median=delays[len(delays)//2]) if delays else None,
                negative_delivery_beyond_5ms=sum(d < -5000-clock_difference for d in delays),
                scope='Host HCI trace timestamps versus Bridge callback; not RF airtime. '
                      'No failure localization unless a delay is actually reproduced. '
                      'Missing/ambiguous matches are not packet-loss proof.',
                packets=matches)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('pklg', type=Path)
    parser.add_argument('bridge', type=Path)
    parser.add_argument('--connection-handle', type=lambda s: int(s, 0))
    parser.add_argument('--att-handle', type=lambda s: int(s, 0))
    args = parser.parse_args()
    frames, counts = notifications(args.pklg)
    if args.connection_handle is not None:
        frames = [f for f in frames if f['connection_handle'] == args.connection_handle]
    if args.att_handle is not None:
        frames = [f for f in frames if f['att_handle'] == args.att_handle]
    inputs, offset, difference = read_bridge(args.bridge)
    result = align(frames, inputs, offset, difference)
    result['capture_counts'] = counts
    print(json.dumps(result, indent=2))
    if not result['matched'] or result['negative_delivery_beyond_5ms']:
        raise SystemExit(2)


if __name__ == '__main__':
    main()
