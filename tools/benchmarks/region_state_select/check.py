"""Compile through the checked native CLI for both accepted and rejected graphs."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent


def compile_export(cli, source, manifest, target, profile):
    with TemporaryDirectory() as tmp:
        work = Path(tmp).resolve()
        main = work / "main.adm"
        main.write_text(source)
        out = work / "build"
        result = subprocess.run(
            [cli, "--experimental-adamas", *(["--scheduler-profile"] if profile else []),
             "--project-root", work, "--source", main, "--output-dir", out,
             "--target", target, "--mode", "release", "--toolchain-manifest", manifest],
            capture_output=True, text=True,
        )
        if result.returncode or json.loads(result.stdout)["status"] != "compiled":
            raise RuntimeError(result.stderr + result.stdout)
        return (out / "scalar_export.h").read_bytes(), (out / "scalar_export.o").read_bytes()


def check(directory, manifest, turn_cost=False):
    variants = ("current", "select", "registers")
    if turn_cost:
        variants += ("turn", "run", "both")
    target = json.loads(manifest.read_text())["target"]
    monitor = (HERE / "monitor.adm").read_text()
    cases = {
        "monitor": (True, monitor),
        "relocated": (True, monitor.replace("incidents = 0", "offset = 0\n  incidents = 0")
                      .replace("incidents", "events").replace("bad == 3", "bad == 5")
                      .replace("good == 2", "good == 4").replace("value >= 200", "value < 122")),
        "alias": (False, monitor.replace("incidents += 1", "bad += 1")),
        "conditional side effect": (False, monitor.replace("active = 0\n        end",
                                                          "active = 0\n        else\n          good += 1\n        end")),
        "dynamic threshold": (False, monitor.replace("good == 2", "good == samples")),
    }
    for name, (converted, source) in cases.items():
        if name != "monitor" and source == monitor:
            raise ValueError(f"fixture mutation failed for {name}")
        for profile in (False, True):
            outputs = [compile_export(directory / f"{v}-cli", source, manifest, target, profile)
                       for v in variants]
            headers, objects = zip(*outputs)
            if len(set(headers)) != 1 or len(set(objects)) != (len(variants) if converted else 1):
                raise RuntimeError(f"unexpected ABI or object comparison for {name}, profile={profile}")
            print(f"PASS {name}, profile={profile}, {'converted' if converted else 'identical fallback'}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--turn-cost", action="store_true", help="include the three Step 64 builds")
    args = parser.parse_args()
    check(args.directory.resolve(), args.manifest.resolve(), args.turn_cost)
