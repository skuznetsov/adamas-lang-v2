#!/usr/bin/env python3
"""Measure complete optimized graph lifetimes in a shared, checked host."""

import argparse
import json
import os
from pathlib import Path
import re
from statistics import median
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
EXPECTED = 55
IMPLEMENTATIONS = ("elided", "counted", "stack", "rust")


def run(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE, **kwargs).stdout


def check_output(*args, **kwargs):
    output = run(*args, **kwargs)
    if output != f"{EXPECTED}\n":
        raise RuntimeError(f"unexpected output from {args[0]}: {output!r}")


def summarize(rows):
    samples = {name: [] for name in IMPLEMENTATIONS}
    for row in rows.splitlines():
        name, sample, ns, iterations, checksum = row.split(",")
        values = samples[name]
        count = int(iterations)
        if (int(sample) != len(values) or int(ns) <= 0 or count != 250_000
                or int(checksum) != EXPECTED * count):
            raise RuntimeError(f"invalid batch: {row}")
        values.append(int(ns) / count)
    for name, values in samples.items():
        if len(values) != 12:
            raise RuntimeError(f"missing samples for {name}")
        print(f"ns_per_graph,{name},median={median(values):.3f},"
              f"min={min(values):.3f},max={max(values):.3f}")


def benchmark(out, assembly):
    manifest = Path(os.environ.get("ADAMAS_TEST_TOOLCHAIN_MANIFEST",
                                   ROOT / "tools/native/toolchain-manifest.json"))
    document = json.loads(manifest.read_text())
    document["native_instance_runtime"]["profile_id"] = "bdwgc-8.2.12-hybrid-arc-v1"
    profile = out / "hybrid.json"
    profile.write_text(json.dumps(document))
    document["native_instance_runtime"]["profile_id"] = "bdwgc-8.2.12-hybrid-stack-v1"
    stack_profile = out / "stack.json"
    stack_profile.write_text(json.dumps(document))
    clang = document["tools"]["clang"]["path"]
    llc = Path(document["tools"]["llc"]["path"])
    objdump = llc.with_name("llvm-objdump")
    objcopy = llc.with_name("llvm-objcopy")
    crystal = Path(os.environ["ADAMAS_CRYSTAL"]).resolve()
    pin = crystal.parent.parent
    env = dict(os.environ, TMPDIR=str(out), CRYSTAL_CACHE_DIR=str(out / "cache"),
               CRYSTAL_PATH=f"{pin}/lib:{pin}/src")
    print(run("rustc", "-vV"), end="")
    print(run(llc, "--version").splitlines()[0])
    project = out / "project"
    project.mkdir()
    (project / "main.cr").write_bytes((HERE / "main.cr").read_bytes())
    check_output(crystal, "run", project / "main.cr", env=env)
    driver = out / "compile"
    run(crystal, "build", "--no-debug", HERE / "compile.cr", "-o", driver, env=env)
    rust = ["rustc", "--edition=2021", "-Copt-level=2", "-Clto=off", "-Cpanic=abort", HERE / "main.rs"]
    run(*rust, "-o", out / "standalone", env=env)
    check_output(out / "standalone")
    objects = []
    for name in IMPLEMENTATIONS:
        raw = out / f"{name}.o"
        renamed = out / f"{name}-host.o"
        renames = ["--redefine-sym", "_printf=_graph_sink"]
        if name == "rust":
            run(*rust, "--cfg", "measured", "--crate-type=lib", "--emit=obj", "-o", raw, env=env)
        else:
            selected = stack_profile if name == "stack" else profile
            schedule = "counted" if name == "counted" else "elided"
            executable = run(driver, project, out / name, selected, schedule, raw, env=env).strip()
            check_output(executable)
            renames.extend(["--redefine-sym", f"_main=_adamas_{name}"])
        run(objcopy, *renames, raw, renamed)
        listing = run(objdump, "-dr", renamed)
        calls = re.findall(r"ARM64_RELOC_BRANCH26\s+_(\w+)", listing)
        if calls.count("graph_sink") != 1 or "printf" in calls:
            raise RuntimeError(f"unexpected output calls in {name}: {calls}")
        if name in ("counted", "elided") and (calls.count("malloc") != 3 or calls.count("free") < 3):
            raise RuntimeError(f"missing heap work in {name}: {calls}")
        if name == "stack" and ("malloc" in calls or "free" in calls):
            raise RuntimeError(f"stack placement was declined: {calls}")
        print(f"call_sites,{name},malloc={calls.count('malloc')},free={calls.count('free')}")
        if assembly:
            print(listing)
        objects.append(renamed)

    exe = out / "measure"
    run(clang, "-O2", "-std=c11", "-fno-lto", "-Wall", "-Wextra", "-Werror",
        f"-DEXPECTED_RESULT={EXPECTED}", HERE / "harness.c", *objects, "-o", exe, env=env)
    batch = run(objdump, "-d", "--disassemble-symbols=_graph_run_batch", exe)
    if not re.search(r"\bblr\s+x\d+", batch):
        raise RuntimeError("missing indirect batch call")
    negative = subprocess.run([exe, "--wrong"], text=True, capture_output=True)
    if (negative.returncode, negative.stdout, negative.stderr) != (1, "", "unexpected graph result\n"):
        raise RuntimeError("negative control failed")
    rows = run(exe)
    print("implementation,sample,elapsed_ns,iterations,checksum")
    print(rows, end="")
    summarize(rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--assembly", action="store_true", help="show the linked inputs with relocations")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="graph-lifetime-") as directory:
        benchmark(Path(directory), args.assembly)
