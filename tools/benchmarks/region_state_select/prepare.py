"""Prepare the Step 63 and optional Step 64 compilers without patching the working tree."""
import argparse
from pathlib import Path
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
BASE = "169f0aa319a01f85a112ac91df97593afe3f8d5d"
SCHEDULER = Path("src/adamas_v2/native/scheduler")


def apply_patch(root, patch):
    subprocess.run(
        ["git", "apply", "--no-index", "--whitespace=error", HERE / patch],
        cwd=root, check=True,
    )


def extract_current(out):
    out.mkdir(parents=True)
    current = out / "current"
    current.mkdir()
    sources = subprocess.check_output(
        ["git", "archive", BASE, "bin", "src", "shard.yml"], cwd=HERE.parents[2]
    )
    subprocess.run(["tar", "-xf", "-"], input=sources, cwd=current, check=True)
    return current


def prepare(out, turn_cost=False):
    current = extract_current(out)
    previous = current
    for variant, patch in (("select", "lowering.patch"), ("registers", "registers.patch")):
        root = out / variant
        shutil.copytree(previous, root)
        apply_patch(root, patch)
        if variant == "select":
            shutil.copyfile(HERE / "state_select.cr", root / SCHEDULER / "state_select.cr")
        if (root / SCHEDULER / "backend.cr").read_bytes() == (previous / SCHEDULER / "backend.cr").read_bytes():
            raise RuntimeError(f"{variant} lowering was not applied")
        previous = root
    if turn_cost:
        for variant, axes in (("turn", ("turn",)), ("run", ("run",)), ("both", ("turn", "run"))):
            root = out / variant
            shutil.copytree(out / "registers", root)
            for axis in axes:
                apply_patch(root, f"{axis}.patch")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="fresh scratch directory outside a checkout")
    parser.add_argument("--turn-cost", action="store_true", help="also prepare the three Step 64 compilers")
    args = parser.parse_args()
    prepare(args.directory.resolve(), args.turn_cost)
