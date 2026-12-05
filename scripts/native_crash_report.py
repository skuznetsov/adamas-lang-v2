"""Clean up asynchronous macOS crash reports from private native controls."""

import os
import pwd
import stat
import time
from pathlib import Path


# ReportCrash can publish more than four seconds after a trap. Crystal specs
# read the same bounded wait from this file.
CRASH_REPORT_WAIT_SECONDS = int(
    (Path(__file__).resolve().parents[1] / "spec/support/native_crash_report_wait_seconds.txt")
    .read_text(encoding="ascii")
)


def clean_crash_report(executable: Path, started_ns: int) -> None:
    """Remove only a fresh macOS crash report named for our private process."""
    # ReportCrash uses the account's home, even when the child has a private HOME.
    uid = os.getuid()
    reports = Path(pwd.getpwuid(uid).pw_dir) / "Library/Logs/DiagnosticReports"
    deadline = time.monotonic() + CRASH_REPORT_WAIT_SECONDS
    while True:
        for report in reports.glob(f"{executable.name}-*.ips"):
            try:
                info = report.lstat()
                if stat.S_ISREG(info.st_mode) and info.st_uid == uid and info.st_mtime_ns >= started_ns:
                    report.unlink()
                    return
            except FileNotFoundError:
                continue
        if time.monotonic() >= deadline:
            return
        time.sleep(0.05)
