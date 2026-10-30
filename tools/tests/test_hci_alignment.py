import importlib.util
import json
from pathlib import Path
import struct
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('align_hci', Path(__file__).parents[1]/'align-hci-input.py')
hci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hci)


def value(uptime=100):
    return bytes([3, 5, 0, 0])+struct.pack('<IIIbbbb', 7, 0, uptime, 30, -40, 0, 0)


def acl(payload, boundary=2):
    return struct.pack('<HH', 0x12 | boundary << 12, len(payload))+payload


def packet(data, us=1000, kind=3, endian='>'):
    return struct.pack(endian+'III', 9+len(data), 1700000000, us)+bytes([kind])+data


def l2cap(uptime=100):
    att = b'\x1b\x34\x00'+value(uptime)
    return struct.pack('<HH', len(att), 4)+att


class AlignmentTests(unittest.TestCase):
    def parse(self, data):
        with tempfile.TemporaryDirectory() as temp:
            p = Path(temp)/'trace.pklg'
            p.write_bytes(data)
            return hci.notifications(p)

    def test_both_endian_and_exact_fields(self):
        for endian in ('>', '<'):
            frames, counts = self.parse(packet(acl(l2cap()), endian=endian))
            self.assertEqual(len(frames), 1)
            self.assertEqual(frames[0]['att_handle'], 0x34)
            self.assertEqual(frames[0]['connection_handle'], 0x12)
            self.assertEqual(frames[0]['y'], -40)
            self.assertEqual(counts['received_acl'], 1)

    def test_fragments_use_complete_pdu_time(self):
        data = l2cap()
        frames, _ = self.parse(packet(acl(data[:10]), 1000)+packet(acl(data[10:], 1), 2000))
        self.assertEqual(frames[0]['hci_wall_us']-frames[0]['hci_first_fragment_us'], 1000)

    def test_outbound_and_wrong_cid_ignored(self):
        wrong_cid = bytearray(l2cap())
        wrong_cid[2] = 5
        frames, _ = self.parse(packet(acl(l2cap()), kind=2)+packet(acl(wrong_cid)))
        self.assertEqual(frames, [])

    def test_upstream_batch_remains_visible(self):
        frames, _ = self.parse(packet(acl(l2cap(100)), 1000)+packet(acl(l2cap(200)), 2000))
        inputs = [dict(f, host_us=us) for f, us in zip(frames, (10000, 11000))]
        report = hci.align(frames, inputs, 1700000000000000, 0)
        self.assertEqual(report['packets'][1]['hci_gap_us'], 1000)
        self.assertEqual(report['packets'][1]['callback_gap_us'], 1000)
        self.assertEqual(report['packets'][1]['delivery_change_us'], 0)

    def test_empty_record_is_legal(self):
        empty = struct.pack('>III', 8, 1700000000, 0)
        frames, _ = self.parse(empty+packet(acl(l2cap())))
        self.assertEqual(len(frames), 1)

    def test_truncated_and_malformed_fail(self):
        data = packet(acl(l2cap()))
        for bad in (data[:-1], data[:5], packet(b'bad'), packet(acl(l2cap()+b'x'))):
            with self.assertRaises(ValueError):
                self.parse(bad)

    def test_match_callback_backlog_without_changing_protection(self):
        frames, _ = self.parse(packet(acl(l2cap(100)), 1000)+packet(acl(l2cap(200)), 101000))
        inputs = [dict(f, event='input', host_us=us, received_us=us, accepted=True)
                  for f, us in zip(frames, (10000, 610000))]
        report = hci.align(frames, inputs, 1700000000000000, 0)
        self.assertEqual(report['matched'], 2)
        self.assertEqual(report['packets'][1]['hci_gap_us'], 100000)
        self.assertEqual(report['packets'][1]['callback_gap_us'], 600000)
        self.assertEqual(report['packets'][1]['delivery_change_us'], 500000)

    def test_ambiguous_duplicates_not_assigned(self):
        frames, _ = self.parse(packet(acl(l2cap())))
        callback = dict(frames[0], host_us=10000)
        result = hci.align(frames*2, [callback], 0, 0)
        self.assertEqual(result['matched'], 0)
        self.assertEqual(result['ambiguous_callbacks'], 1)

    def test_multiple_routes_rejected(self):
        frames, _ = self.parse(packet(acl(l2cap(100)))+packet(acl(l2cap(200))))
        frames[1]['connection_handle'] = 99
        inputs = [dict(f, host_us=n) for n, f in enumerate(frames)]
        with self.assertRaises(ValueError):
            hci.align(frames, inputs, 0, 0)

    def test_clock_step_or_overwritten_capture_rejected(self):
        rows = [dict(event='start', host_us=1000000, wall_time=1700000001.0),
                dict(event='finish', host_us=2000000, wall_time=1700000003.0, overwritten_records=0)]
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)/'bridge.jsonl'
            path.write_text('\n'.join(json.dumps(r) for r in rows))
            with self.assertRaises(ValueError):
                hci.read_bridge(path)
            rows[1]['wall_time'] = 1700000002.0
            path.write_text('\n'.join(json.dumps(r) for r in rows))
            self.assertEqual(hci.read_bridge(path)[2], 0)
            rows[1]['overwritten_records'] = 1
            path.write_text('\n'.join(json.dumps(r) for r in rows))
            with self.assertRaises(ValueError):
                hci.read_bridge(path)


if __name__ == '__main__':
    unittest.main()
