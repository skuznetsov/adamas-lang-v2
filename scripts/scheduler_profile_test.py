from hashlib import sha256
import json
import unittest

from scheduler_profile import summarize


class SchedulerProfileTest(unittest.TestCase):
    source = b"header\r\n  call()\r\n"

    def record(self, **updates):
        data = dict(schema=1, export="entry_profile", source_sha256=sha256(self.source).hexdigest(),
                    sites=[[0, 1], [2, 4], [2, 5]], saturated=0, dispatches=10,
                    read_calls=2, read_bytes=1, read_retries=1, write_calls=0, write_bytes=0,
                    poll_slots=42, admission_polls=1, poll_calls=1, blocking_polls=0)
        data.update(updates)
        return json.dumps(data)

    def test_merges_steps_on_the_same_line_across_invocations(self):
        totals, rows = summarize(self.source, [self.record(), self.record()])
        self.assertEqual((totals["runs"], totals["dispatches"], totals["poll_slots"]), (2, 20, 84))
        self.assertEqual(rows, [(2, 18, "call()"), (0, 2, "<synthetic>")])

    def test_counts_initial_entries_and_accepts_legacy_profiles(self):
        totals, _ = summarize(self.source, [self.record(fused_steps=7), self.record()])
        self.assertEqual((totals["fused_steps"], totals["scheduler_entries"]), (7, 13))

    def test_reactor_counts_can_be_merged_with_legacy_profiles(self):
        parts = dict(reactor_creates=1, reactor_closes=1, reactor_updates=2, reactor_waits=1,
                     reactor_events=2, reactor_fallbacks=0)
        totals, _ = summarize(self.source, [self.record(**parts), self.record(), self.record(**parts)])
        self.assertEqual([totals[key] for key in parts], [2, 2, 4, 2, 4, 0])
        for changes in (dict(reactor_creates=0), dict(reactor_waits=2), dict(reactor_events=129),
                        dict(reactor_updates=0), dict(reactor_fallbacks=2), dict(reactor_events=False)):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                summarize(self.source, [self.record(**{**parts, **changes})])
        with self.assertRaises(ValueError):
            summarize(self.source, [self.record(reactor_waits=1)])

    def test_quanta_are_a_subset_of_fused_turns(self):
        parts = dict(fused_steps=9, quantum_steps=8, quantum_batches=1, max_quantum=4)
        totals, _ = summarize(self.source, [self.record(**parts), self.record(**parts), self.record()])
        self.assertEqual((totals["quantum_steps"], totals["quantum_batches"], totals["max_quantum"],
                          totals["scheduler_entries"]), (16, 2, 4, 12))
        for changes in (dict(quantum_steps=10), dict(quantum_batches=0), dict(max_quantum=1),
                        dict(quantum_steps=7), dict(max_quantum=5), dict(quantum_batches=True)):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                summarize(self.source, [self.record(**{**parts, **changes})])
        with self.assertRaises(ValueError):
            summarize(self.source, [self.record(quantum_steps=0)])

    def test_accepts_long_and_legacy_quanta_but_rejects_an_oversized_group(self):
        for largest in (32, 64, 127, 128, 255, 256, 257):
            turns = 2 * largest
            record = self.record(dispatches=turns + 1, sites=[[1, turns + 1]],
                                 fused_steps=turns, quantum_steps=turns,
                                 quantum_batches=1, max_quantum=largest)
            if largest == 257:
                with self.assertRaises(ValueError):
                    summarize(self.source, [record])
            else:
                totals, _ = summarize(self.source, [record])
                self.assertEqual(totals["max_quantum"], largest)

    def test_rejects_stale_incomplete_and_mixed_records(self):
        for changes in (dict(source_sha256="stale"), dict(schema=2), dict(dispatches=11),
                        dict(fused_steps=10), dict(fused_steps=11), dict(fused_steps=True),
                        dict(saturated=1), dict(sites=[[0, 1], [2, 9]]), dict(export="other"),
                        dict(sites=[[44, 10]]), dict(read_calls=True), dict(read_bytes=-1),
                        dict(sites=[[0, 1], [2, 4], [2, 5.0]]), dict(read_calls=1 << 64)):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                summarize(self.source, [self.record(), self.record(**changes)])
        with self.assertRaises(ValueError):
            summarize(self.source, [])


if __name__ == "__main__":
    unittest.main()
