import os
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

@unittest.skipUnless(os.name == "posix", "requires POSIX file ownership")
class NativeCrashReportTest(unittest.TestCase):
    def test_removes_a_delayed_owned_report_and_preserves_other_files(self):
        import native_crash_report

        with tempfile.TemporaryDirectory() as scratch:
            home = Path(scratch)
            reports = home / "Library/Logs/DiagnosticReports"
            reports.mkdir(parents=True)
            executable = home / "adamas-test-probe"
            old_report = reports / "adamas-test-probe-old.ips"
            new_report = reports / "adamas-test-probe-new.ips"
            other_report = reports / "other-probe-new.ips"
            started_ns = 2_000_000_000

            def publish(path, mtime_ns):
                path.touch()
                os.utime(path, ns=(mtime_ns, mtime_ns))

            publish(old_report, started_ns - 1)
            publish(other_report, started_ns + 1)

            elapsed_ms = 0

            def sleep(seconds):
                nonlocal elapsed_ms
                elapsed_ms += round(seconds * 1000)
                self.assertLess(elapsed_ms, 5500, "cleanup exceeded the bounded wait")
                if elapsed_ms == 4050:
                    publish(new_report, started_ns + 1)

            clock = SimpleNamespace(monotonic=lambda: elapsed_ms / 1000, sleep=sleep)
            with mock.patch.object(native_crash_report, "time", clock), mock.patch.object(
                native_crash_report.pwd, "getpwuid", return_value=SimpleNamespace(pw_dir=home)
            ):
                native_crash_report.clean_crash_report(executable, started_ns)

            self.assertEqual(elapsed_ms, 4050)
            self.assertEqual(set(reports.iterdir()), {old_report, other_report})


if __name__ == "__main__":
    unittest.main()
