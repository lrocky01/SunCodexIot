import importlib.util
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location('input_trace', Path(__file__).parents[1] / 'analyze-input-trace.py')
trace = importlib.util.module_from_spec(spec)
spec.loader.exec_module(trace)


def frame(device, host, x=100, boot=1, flags=5):
    return dict(device_ms=device, host_us=host*1000, boot=boot, flags=flags, x=x, y=0, gx=0, gy=0)


class InputTraceTests(unittest.TestCase):
    def test_arrival_delay_and_batching_are_distinct_from_board_cadence(self):
        result = trace.summarize([frame(0,1000),frame(100,1800),frame(200,1801),frame(220,1820,x=0)])
        self.assertEqual(result['host_gaps_over_180ms'],1)
        self.assertEqual(result['bursts_under_10ms_after_device_80ms'],1)
        self.assertEqual(result['device_gap_ms']['max'],100)
        self.assertEqual(len(result['release_pairs']),1)

    def test_reboot_idle_reordering_and_duplicates_do_not_count_as_motion_jitter(self):
        result = trace.summarize([frame(0,0),frame(0,1),frame(1000,1000),frame(900,1001),frame(0,1002,boot=2)])
        self.assertEqual(result['adjacent_moving_pairs'],0)
        self.assertEqual(result['duplicates'],1)
        self.assertEqual(result['reordered'],1)

    def test_uptime_wrap_is_valid_but_blocked_input_does_not_move(self):
        result = trace.summarize([frame(0xfffffff0,0),frame(84,100),frame(184,200,flags=13)])
        self.assertEqual(result['device_gap_ms']['max'],100)
        self.assertEqual(result['moving_frames'],2)
        self.assertEqual(len(result['release_pairs']),1)

    def test_bridge_pointer_rows_are_not_mistaken_for_ble_input(self):
        pointer = dict(frame(100,1100), event='pointer', tick_gap_us=16667,
                       reason='stale-or-missing', input_age_ms=190, output_cost_us=0)
        result=trace.summarize([frame(0,1000),pointer,frame(100,1200)])
        self.assertEqual(result['frames'],2)
        self.assertEqual(result['host_gap_ms']['max'],200)
        self.assertEqual(result['bridge_stale_pointer_ticks'],1)
        missing=dict(pointer);missing.pop('device_ms');missing.pop('boot')
        result=trace.summarize([missing])
        self.assertEqual(result['bridge_stale_pointer_ticks'],0)
        self.assertEqual(result['bridge_missing_frame_pointer_ticks'],1)

    def test_empty_trace_is_not_a_pass(self):
        result=trace.summarize([])
        self.assertEqual(result['moving_frames'],0)
        self.assertIsNone(result['host_gap_ms']['max'])


if __name__ == '__main__':
    unittest.main()
