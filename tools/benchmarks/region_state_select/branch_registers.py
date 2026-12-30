"""Prepare or check the Step 65 compiler experiment with the original control flow."""
import argparse
import json
from pathlib import Path
import shutil

from check import compile_export
from prepare import HERE, SCHEDULER, apply_patch, extract_current


def prepare(directory):
    current = extract_current(directory)
    branch = directory / "branch"
    shutil.copytree(current, branch)
    apply_patch(branch, "branch_registers.patch")
    runtime = (branch / SCHEDULER / "runtime.c").read_text()
    for required in ("ad_zero(&r->tasks[0], sizeof(r->tasks[0]));",
                     "ad_copy(child->v, t->v, AD_LOCALS);"):
        if required not in runtime:
            raise RuntimeError("Recheck task slot initialization before promoting conditional writes")


def check(directory, manifest):
    target = json.loads(manifest.read_text())["target"]
    monitor = (HERE / "monitor.adm").read_text()
    renamed = monitor.replace("incidents = 0", "pad = 0\n  incidents = 0").replace(
        "incidents", "events").replace("value >= 200", "value < 122")

    def extra(count):
        init = "".join(f"extra{i} = 0\n  " for i in range(count))
        bump = "".join(f"extra{i} += 1\n          " for i in range(count))
        return monitor.replace("active = 0", init + "active = 0", 1).replace(
            "incidents += 1", bump + "incidents += 1")

    nested = monitor.replace("      if value >= 200", """      while good < 0
        good += 1
      end
      if value >= 200""")
    for name, source, changed in (("monitor", monitor, True), ("relocated", renamed, True),
                                  ("eight words", extra(1), True), ("over cap", extra(2), False),
                                  ("nested", nested, False)):
        if name != "monitor" and source == monitor:
            raise RuntimeError(f"unchanged fixture for {name}")
        for profile in (False, True):
            ordinary, branch = [
                compile_export(directory / f"{variant}-cli", source, manifest, target, profile)
                for variant in ("current", "branch")
            ]
            if ordinary[0] != branch[0] or (ordinary[1] != branch[1]) != changed:
                raise RuntimeError(f"unexpected ABI or object for {name}, profile={profile}")
            print(f"PASS {name}, profile={profile}, {'promoted' if changed else 'identical fallback'}",
                  flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--check", type=Path, metavar="MANIFEST",
                        help="test the two compiled CLIs instead of extracting sources")
    args = parser.parse_args()
    if args.check:
        check(args.directory.resolve(), args.check.resolve())
    else:
        prepare(args.directory.resolve())
