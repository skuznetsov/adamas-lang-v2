#!/usr/bin/env python3
import argparse
import json
import os
from pathlib import Path
import re
from statistics import median, quantiles
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FACTORY_SYMBOLS = ("wrap", "item", "read")
LOOPS = {"loops": ("fibonacci", "gcd", "rows", "walk"),
         "arrays": ("sum", "follow", "tally", "primes", "sort")}
CALLS = 8388608


def run(args, **kwargs):
    return subprocess.run([str(x) for x in args], check=True, text=True, **kwargs)


def name_rust_factory(tools, crate, out):
    """Give the crate's safe function pointers the C names used by the harness."""
    symbols = run([tools / "llvm-nm", "--defined-only", "--just-symbol-name", crate],
                  capture_output=True).stdout.split()
    renames = []
    for name in FACTORY_SYMBOLS:
        for pattern, public in ((rf"\d+RUST_{name.upper()}_KEEP$", f"_rust_{name}"),
                                (rf"\d+rust_{name}$", f"_rust_{name}_body")):
            found = [symbol for symbol in symbols if re.search(pattern, symbol)]
            if len(found) != 1:
                raise RuntimeError(f"expected one symbol for {public}, found {len(found)}")
            renames += [f"--redefine-sym={found[0]}={public}", f"--globalize-symbol={found[0]}"]
    run([tools / "llvm-objcopy", *renames, crate, out])


def measure(exe, runs, workloads, unit):
    """Run the harness in separate processes. Return each group's ns per unit by run."""
    keys = [(w, i) for w in workloads for i in ("adamas", "rust")]
    groups = {key: [] for key in keys}
    # Every sample of a loop runs the same number of iterations.
    counts = {} if unit == "iteration" else dict.fromkeys(workloads, CALLS)
    print(f"run,workload,implementation,sample,elapsed_ns,{unit}s,checksum")
    for index in range(runs):
        values = {key: [] for key in keys}
        for line in run([exe], capture_output=True).stdout.splitlines():
            workload, implementation, sample, ns, count, _ = line.split(",")
            group = values[workload, implementation]
            if (int(sample) != len(group) or int(ns) <= 0
                    or not 0 < int(count) == counts.setdefault(workload, int(count))):
                raise RuntimeError(f"invalid sample: {line}")
            group.append(int(ns) / int(count))
            print(f"{index},{line}")
        for key in keys:
            if len(values[key]) != 12:
                raise RuntimeError(f"incomplete samples for {key}")
            groups[key].append(values[key])
    return groups


def report(groups, workloads, unit):
    for key, runs in groups.items():
        name = ",".join(key)
        samples = [value for values in runs for value in values]
        low, _, high = quantiles(samples, n=4)
        print(f"median_ns_per_{unit},{name},{median(samples):.3f}")
        print(f"quartiles_ns_per_{unit},{name},{low:.3f},{high:.3f}")
        print(f"range_ns_per_{unit},{name},{min(samples):.3f},{max(samples):.3f}")
        # Interference only adds time. The spread of the best sample of each
        # process shows how far the overall best can be trusted.
        best = [min(values) for values in runs]
        print(f"best_of_each_run_ns_per_{unit},{name},{min(best):.3f},{median(best):.3f},{max(best):.3f}")
    for workload in workloads:
        adamas, rust = ([min(values) for values in groups[workload, name]] for name in ("adamas", "rust"))
        lower = sum(a < b for a, b in zip(adamas, rust))
        higher = sum(a > b for a, b in zip(adamas, rust))
        print(f"adamas_vs_rust,{workload},{min(adamas) / min(rust):.4f},"
              f"{median(a / b for a, b in zip(adamas, rust)):.4f},{lower},{higher}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=1, help="separate processes to measure (default: 1)")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--update", action="store_true", help="measure a field update and its returned value")
    modes.add_argument("--step", action="store_true", help="measure a conditional checked/wrapping update")
    modes.add_argument("--factory", action="store_true",
                       help="measure a two-object factory, its selected link and a checked read")
    modes.add_argument("--loops", action="store_true",
                       help="measure methods with loops over fields and locals")
    modes.add_argument("--arrays", action="store_true",
                       help="measure methods with loops over Int32 array fields")
    parser.add_argument("--rust-first", action="store_true",
                        help="link Rust before Adamas to check for code placement effects")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    mode = next((name for name in ("arrays", "factory", "loops", "step", "update") if getattr(args, name)), "bump")
    with tempfile.TemporaryDirectory(prefix="field-access-") as tmp:
        out = Path(tmp)
        env = os.environ.copy()
        env["CRYSTAL_CACHE_DIR"] = str(out / "cache")
        manifest = Path(env.get("ADAMAS_TEST_TOOLCHAIN_MANIFEST", ROOT / "tools/native/toolchain-manifest.json"))
        document = json.loads(manifest.read_text())
        document["native_instance_runtime"]["profile_id"] = (
            "bdwgc-8.2.12-hybrid-stack-v1" if mode != "bump" else "bdwgc-8.2.12-hybrid-arc-v1"
        )
        env["ADAMAS_FIELD_MODE"] = mode
        profile = out / "manifest.json"
        profile.write_text(json.dumps(document))
        driver = out / "compile"
        run([env["ADAMAS_CRYSTAL"], "build", "--no-debug", HERE / "compile.cr", "-o", driver], env=env)
        emitted = out / "emitted.o"
        env["ADAMAS_FIELD_OBJECT"] = str(emitted)
        fixture = {"bump": "instance-bridge-thread-publication", "update": "instance-stack-update",
                   "step": "instance-bridge-field-calls",
                   "factory": "instance-bridge-independent-factories",
                   "loops": "instance-method-loops",
                   "arrays": "instance-array-methods"}[mode]
        run([driver, ROOT / "spec/native/fixtures" / fixture, out / "product", profile], env=env)
        obj = out / "adamas.o"
        llc = Path(document["tools"]["llc"]["path"])
        objcopy = llc.with_name("llvm-objcopy")
        run(["rustc", "-vV"])
        print(run([llc, "--version"], capture_output=True).stdout.splitlines()[0], flush=True)
        run([objcopy, "--redefine-sym", "_main=_adamas_fixture_main", emitted, obj])
        # Checked arithmetic needs std for its abort path.
        rust = out / ("librust.a" if mode in ("step", "factory", *LOOPS) else "rust.o")
        rust_mode = {"step": ["--cfg", "conditional_update", "--crate-type=staticlib"],
                     **dict.fromkeys(LOOPS, ["--crate-type=staticlib"]),
                     "factory": ["--crate-type=staticlib", f"--emit=link,obj={out / 'factory.o'}"],
                     }.get(mode, ["--crate-type=lib", "--emit=obj"])
        run(["rustc", "--edition=2021", *rust_mode, "-Copt-level=2", "-Coverflow-checks=off",
             "-Cpanic=abort", "-Clto=off",
             HERE / {"factory": "factory.rs", "loops": "loops.rs", "arrays": "arrays.rs"}.get(mode, "leaf.rs"), "-o", rust])
        rust_inputs = [rust]
        if mode == "factory":
            # The renamed object comes first. The archive then supplies only std.
            named = out / "factory_named.o"
            name_rust_factory(llc.parent, out / "factory.o", named)
            rust_inputs = [named, rust]
        exe = out / "measure"
        flags = ["-DFIELD_UPDATE"] if mode == "update" else []
        harness = HERE / {"step": "step_harness.c", "factory": "factory_harness.c",
                          "loops": "loop_harness.c", "arrays": "array_harness.c"}.get(mode, "harness.c")
        run([document["tools"]["clang"]["path"], "-O2", "-fno-lto", "-Wall", "-Wextra",
             "-Werror", *flags, harness,
             *([*rust_inputs, obj] if args.rust_first else [obj, *rust_inputs]), "-o", exe])
        objdump = llc.with_name("llvm-objdump")
        symbols = ["_adamas_" + mode, "_rust_" + mode]
        if mode == "factory":
            symbols = ([f"_adamas_{name}" for name in FACTORY_SYMBOLS]
                       + [f"_rust_{name}_body" for name in FACTORY_SYMBOLS])
        if mode in LOOPS:
            symbols = [f"_{language}_{name}" for name in LOOPS[mode] for language in ("adamas", "rust")]
        for symbol in symbols:
            listing = run([objdump, "--disassemble", "--disassemble-symbols=" + symbol, exe],
                          capture_output=True).stdout
            if f"<{symbol}>:" not in listing:
                raise RuntimeError(f"missing disassembly of {symbol}")
            print(listing, end="")
        workloads, unit = (LOOPS[mode], "iteration") if mode in LOOPS else (("hot", "shuffled"), "call")
        report(measure(exe, args.runs, workloads, unit), workloads, unit)


if __name__ == "__main__":
    main()
