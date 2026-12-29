from contextlib import redirect_stdout
from hashlib import sha256
import io
import json
from pathlib import Path
import tempfile
from unittest.mock import patch
import unittest

from scheduler_profile import main, summarize


class SchedulerProfileTest(unittest.TestCase):
    source = b"header\r\n  call()\r\n"

    def record(self, **updates):
        data = dict(schema=1, export="entry_profile", source_sha256=sha256(self.source).hexdigest(),
                    sites=[[0, 1], [2, 4], [2, 5]], saturated=0, dispatches=10,
                    read_calls=2, read_bytes=1, read_retries=1, write_calls=0, write_bytes=0,
                    poll_slots=42, admission_polls=1, poll_calls=1, blocking_polls=0)
        data.update(updates)
        return json.dumps(data)

    def nonblocking(self, **updates):
        data = dict(nonblocking_signals=0, nonblocking_active=0, nonblocking_progress=0,
                    nonblocking_errors=0, nonblocking_useful=0, nonblocking_interrupts=0,
                    nonblocking_slots=0, nonblocking_dormant=0, nonblocking_validations=0,
                    nonblocking_commits=0, nonblocking_committed_steps=0,
                    nonblocking_validation_useful=0)
        data.update(updates)
        return data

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

    def test_nonblocking_extension_is_all_or_none_and_legacy_profiles_stay_unknown(self):
        totals, _ = summarize(self.source, [self.record()])
        self.assertNotIn("nonblocking_signals", totals)
        self.assertNotIn("nonblocking_profile_runs", totals)

        fields = self.nonblocking()
        totals, _ = summarize(self.source, [self.record(**fields)])
        self.assertEqual(totals["nonblocking_profile_runs"], 1)
        self.assertEqual(totals["nonblocking_signals"], 0)
        for key in fields:
            with self.subTest(field=key), self.assertRaises(ValueError):
                summarize(self.source, [self.record(**{key: 0})])

    def test_nonblocking_counters_aggregate_only_profiled_runs(self):
        first = self.nonblocking(nonblocking_signals=1, nonblocking_active=1,
                                 nonblocking_progress=1, nonblocking_useful=1,
                                 nonblocking_slots=2)
        second = self.nonblocking(nonblocking_errors=1, nonblocking_useful=1,
                                  nonblocking_interrupts=1, nonblocking_slots=3,
                                  nonblocking_validations=2, nonblocking_commits=1,
                                  nonblocking_committed_steps=2,
                                  nonblocking_validation_useful=1)
        totals, _ = summarize(self.source, [
            self.record(poll_calls=1, **first),
            self.record(poll_calls=9, **second),
            self.record(poll_calls=3, blocking_polls=1),
        ])
        self.assertEqual((totals["runs"], totals["nonblocking_profile_runs"],
                          totals["nonblocking_unprofiled_runs"],
                          totals["nonblocking_profiled_denominator"]), (3, 2, 1, 10))
        self.assertEqual([totals[key] for key in (
            "nonblocking_signals", "nonblocking_active", "nonblocking_progress",
            "nonblocking_errors", "nonblocking_useful", "nonblocking_interrupts",
            "nonblocking_slots", "nonblocking_validations", "nonblocking_commits",
            "nonblocking_committed_steps", "nonblocking_validation_useful",
        )], [1, 1, 1, 1, 2, 1, 5, 2, 1, 2, 1])

    def test_dormant_batch_can_commit_without_active_or_useful_io(self):
        parts = self.nonblocking(nonblocking_signals=1, nonblocking_dormant=1,
                                 nonblocking_validations=1, nonblocking_commits=1,
                                 nonblocking_committed_steps=2)
        totals, _ = summarize(self.source, [self.record(poll_calls=3, **parts)])
        self.assertEqual((totals["nonblocking_dormant"], totals["nonblocking_commits"],
                          totals["nonblocking_useful"]), (1, 1, 0))

    def test_useful_is_the_union_of_progress_and_errors(self):
        overlapping = self.nonblocking(nonblocking_signals=1, nonblocking_active=1,
                                       nonblocking_progress=1, nonblocking_errors=1,
                                       nonblocking_useful=1)
        disjoint = self.nonblocking(nonblocking_signals=1, nonblocking_active=1,
                                    nonblocking_progress=1, nonblocking_errors=1,
                                    nonblocking_useful=2)
        totals, _ = summarize(self.source, [
            self.record(poll_calls=2, **overlapping),
            self.record(poll_calls=3, **disjoint),
        ])
        self.assertEqual((totals["nonblocking_progress"], totals["nonblocking_errors"],
                          totals["nonblocking_useful"]), (2, 2, 3))

    def test_nonblocking_cli_displays_aggregated_rates_and_version_coverage(self):
        first = self.nonblocking(nonblocking_signals=1, nonblocking_active=1,
                                 nonblocking_progress=1, nonblocking_useful=1)
        second = self.nonblocking(nonblocking_errors=1, nonblocking_useful=1)
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "input.adm"
            profile = Path(directory) / "profile.jsonl"
            source.write_bytes(self.source)
            profile.write_text("\n".join((
                self.record(poll_calls=1, **first),
                self.record(poll_calls=9, **second),
                self.record(poll_calls=3, blocking_polls=1),
            )) + "\n", encoding="utf-8")
            output = io.StringIO()
            with patch("sys.argv", ["scheduler_profile.py", str(source), str(profile)]), \
                    redirect_stdout(output):
                main()
        rendered = output.getvalue()
        self.assertIn("nonblocking_profile_runs=2", rendered)
        self.assertIn("nonblocking_unprofiled_runs=1", rendered)
        self.assertIn("nonblocking_profiled_denominator=10", rendered)
        self.assertIn("signals=1/10 (10.0%)", rendered)
        self.assertIn("ordinary_useful=2/10 (20.0%)", rendered)

    def test_nonblocking_rates_with_zero_denominator_are_n_a(self):
        parts = self.nonblocking()
        totals, _ = summarize(self.source, [self.record(
            poll_calls=1, blocking_polls=1, **parts)])
        self.assertEqual(totals["nonblocking_profiled_denominator"], 0)
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "input.adm"
            profile = Path(directory) / "profile.jsonl"
            source.write_bytes(self.source)
            profile.write_text(self.record(poll_calls=1, blocking_polls=1, **parts) + "\n",
                               encoding="utf-8")
            output = io.StringIO()
            with patch("sys.argv", ["scheduler_profile.py", str(source), str(profile)]), \
                    redirect_stdout(output):
                main()
        self.assertIn("signals=0/0 (n/a)", output.getvalue())

    def test_nonblocking_counter_invariants_are_checked(self):
        invalid = (
            dict(nonblocking_progress=1, nonblocking_active=0, nonblocking_signals=1),
            dict(nonblocking_active=2, nonblocking_signals=1),
            dict(nonblocking_signals=2),
            dict(nonblocking_signals=1, nonblocking_interrupts=1),
            dict(nonblocking_errors=1, nonblocking_useful=0),
            dict(nonblocking_useful=1),
            dict(nonblocking_signals=1, nonblocking_active=1, nonblocking_dormant=1),
            dict(nonblocking_signals=1, nonblocking_errors=1, nonblocking_useful=1,
                 nonblocking_dormant=1),
            dict(nonblocking_validations=2),
            dict(nonblocking_commits=1),
            dict(nonblocking_commits=1, nonblocking_committed_steps=1),
            dict(nonblocking_commits=1, nonblocking_committed_steps=17),
            dict(nonblocking_slots=43),
            dict(nonblocking_signals=True),
            dict(nonblocking_slots=1 << 64),
        )
        for changes in invalid:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                summarize(self.source, [self.record(**self.nonblocking(**changes))])

        invalid_records = (
            dict(saturated=1, **self.nonblocking()),
            dict(poll_calls=3, nonblocking_signals=1, nonblocking_active=1,
                 nonblocking_progress=1, nonblocking_errors=1, nonblocking_useful=3),
            dict(poll_calls=4, nonblocking_validations=1, nonblocking_commits=1,
                 nonblocking_validation_useful=1, nonblocking_useful=1,
                 nonblocking_errors=1, nonblocking_committed_steps=2),
            dict(poll_calls=2, nonblocking_errors=1, nonblocking_useful=1,
                 nonblocking_validation_useful=2),
            dict(poll_calls=2, nonblocking_errors=2, nonblocking_useful=2,
                 nonblocking_validations=2),
        )
        for changes in invalid_records:
            base = {key: value for key, value in changes.items() if not key.startswith("nonblocking_")}
            counters = {key: value for key, value in changes.items() if key.startswith("nonblocking_")}
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                summarize(self.source, [self.record(**base, **self.nonblocking(**counters))])

        with self.assertRaises(ValueError):
            summarize(self.source, [self.record(poll_calls=0, blocking_polls=1,
                                                **self.nonblocking())])
        with self.assertRaises(ValueError):
            summarize(self.source, [self.record(poll_calls=1, blocking_polls=1,
                                                **self.nonblocking(nonblocking_slots=1))])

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
