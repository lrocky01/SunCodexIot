import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('delivery', Path(__file__).parents[1]/'analyze-delivery-timing.py')
delivery = importlib.util.module_from_spec(spec)
spec.loader.exec_module(delivery)


def frame(device, host_us, boot=1, accepted=True):
    return dict(event='input', device_ms=device, host_us=host_us, boot=boot,
                flags=5, x=100, y=0, gx=0, gy=0, accepted=accepted)


class DeliveryTimingTests(unittest.TestCase):
    def test_constant_offset_and_latency_cannot_reveal_absolute_age(self):
        result = delivery.analyze([frame(0, 1000000), frame(100, 1100000)])
        self.assertEqual(result['max_added_delay_lower_bound_ms'], 0)

    def test_accumulated_history_and_arrival_based_false_freshness(self):
        rows = [frame(0, 1000000), frame(100, 1990000),
                dict(event='pointer', boot=1, device_ms=100, host_us=1995000,
                     reason='move-call', input_age_ms=5)]
        rows += [frame(200+i*100, 1991000+i*1000) for i in range(8)]
        result = delivery.analyze(rows)
        self.assertEqual(result['max_added_delay_lower_bound_ms'], 887.9)
        self.assertEqual(result['move_calls_using_snapshot_lower_bound_at_least_180ms'], 1)
        self.assertEqual(result['unmatched_move_calls'], 0)
        burst = result['worst_gap_followed_by_100ms_arrival_window']
        self.assertEqual((burst['packets'], burst['source_span_ms'], burst['arrival_span_ms']), (9, 800, 8))

    def test_handoff_bound_requires_verified_single_producer_contract(self):
        rows = [frame(0, 1000000), frame(100, 1990000), frame(200, 1991000)]
        self.assertIsNone(delivery.analyze(rows)['post_producer_handoff'])
        bound = delivery.analyze(rows, serial_producer=True)['post_producer_handoff']
        self.assertEqual(bound['max_delay_lower_bound_ms'], 785.8)
        self.assertEqual(bound['bounded_adjacent_pairs'], 2)
        self.assertEqual(bound['packets_with_lower_bound_at_least_180ms'], 1)

    def test_declared_clock_rate_tolerance_is_not_reported_as_transport_delay(self):
        rows = [frame(0, 1000000), frame(10000, 11010000)]
        self.assertEqual(delivery.analyze(rows)['max_added_delay_lower_bound_ms'], 0)
        self.assertEqual(delivery.analyze(rows, drift_ppm=0)['max_added_delay_lower_bound_ms'], 8)

    def test_wrap_reboot_and_reordering_do_not_manufacture_delay(self):
        rows = [frame(0xfffffff0, 1000000), frame(84, 1100000),
                frame(70, 1101000), frame(0, 2000000, boot=2), frame(100, 2100000, boot=2)]
        result = delivery.analyze(rows)
        self.assertEqual(result['input_frames'], 4)
        self.assertEqual(result['reordered_or_host_time_reversed_frames'], 1)
        self.assertEqual(result['max_added_delay_lower_bound_ms'], 0)

    def test_unaccepted_input_is_not_used_to_explain_pointer_output(self):
        rows = [frame(0, 1000000), frame(100, 1990000, accepted=False),
                dict(event='pointer', host_us=1995000, boot=1, device_ms=100, reason='move-call')]
        result = delivery.analyze(rows)
        self.assertEqual(result['inputs_with_lower_bound_at_least_180ms'], 1)
        self.assertEqual(result['accepted_inputs_with_lower_bound_at_least_180ms'], 0)
        self.assertEqual(result['unmatched_move_calls'], 1)

    def test_invalid_bounds_and_empty_evidence(self):
        with self.assertRaises(ValueError):
            delivery.analyze([], drift_ppm=-1)
        with self.assertRaises(ValueError):
            delivery.analyze([], quantization_us=-1)
        with self.assertRaises(ValueError):
            delivery.analyze([], drift_ppm=0.5)
        self.assertEqual(delivery.analyze([])['input_frames'], 0)


if __name__ == '__main__':
    unittest.main()
