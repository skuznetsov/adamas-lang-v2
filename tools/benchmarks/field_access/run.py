#!/usr/bin/env python3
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
FACTORY_SYMBOLS = ("wrap", "item", "read")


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


def main():
    parser = argparse.ArgumentParser()
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--update", action="store_true", help="measure a field update and its returned value")
    modes.add_argument("--step", action="store_true", help="measure a conditional checked/wrapping update")
    modes.add_argument("--factory", action="store_true",
                       help="measure a two-object factory, its selected link and a checked read")
    args = parser.parse_args()
    mode = next((name for name in ("factory", "step", "update") if getattr(args, name)), "bump")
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
                   "factory": "instance-bridge-independent-factories"}[mode]
        run([driver, ROOT / "spec/native/fixtures" / fixture, out / "product", profile], env=env)
        obj = out / "adamas.o"
        llc = Path(document["tools"]["llc"]["path"])
        objcopy = llc.with_name("llvm-objcopy")
        run(["rustc", "-vV"])
        print(run([llc, "--version"], capture_output=True).stdout.splitlines()[0], flush=True)
        run([objcopy, "--redefine-sym", "_main=_adamas_fixture_main", emitted, obj])
        # Checked arithmetic needs std for its abort path.
        rust = out / ("librust.a" if mode in ("step", "factory") else "rust.o")
        rust_mode = {"step": ["--cfg", "conditional_update", "--crate-type=staticlib"],
                     "factory": ["--crate-type=staticlib", f"--emit=link,obj={out / 'factory.o'}"],
                     }.get(mode, ["--crate-type=lib", "--emit=obj"])
        run(["rustc", "--edition=2021", *rust_mode, "-Copt-level=2", "-Coverflow-checks=off",
             "-Cpanic=abort", "-Clto=off",
             HERE / ("factory.rs" if mode == "factory" else "leaf.rs"), "-o", rust])
        rust_inputs = [rust]
        if mode == "factory":
            # The renamed object comes first. The archive then supplies only std.
            named = out / "factory_named.o"
            name_rust_factory(llc.parent, out / "factory.o", named)
            rust_inputs = [named, rust]
        exe = out / "measure"
        flags = ["-DFIELD_UPDATE"] if mode == "update" else []
        harness = HERE / {"step": "step_harness.c", "factory": "factory_harness.c"}.get(mode, "harness.c")
        run([document["tools"]["clang"]["path"], "-O2", "-fno-lto", "-Wall", "-Wextra",
             "-Werror", *flags, harness, obj, *rust_inputs, "-o", exe])
        objdump = llc.with_name("llvm-objdump")
        symbols = ["_adamas_" + mode, "_rust_" + mode]
        if mode == "factory":
            symbols = ([f"_adamas_{name}" for name in FACTORY_SYMBOLS]
                       + [f"_rust_{name}_body" for name in FACTORY_SYMBOLS])
        for symbol in symbols:
            listing = run([objdump, "--disassemble", "--disassemble-symbols=" + symbol, exe],
                          capture_output=True).stdout
            if f"<{symbol}>:" not in listing:
                raise RuntimeError(f"missing disassembly of {symbol}")
            print(listing, end="")
        samples = run([exe], capture_output=True).stdout
        print("workload,implementation,sample,elapsed_ns,calls,checksum")
        print(samples, end="")
        groups = {(w, i): [] for w in ("hot", "shuffled") for i in ("adamas", "rust")}
        for line in samples.splitlines():
            workload, implementation, sample, ns, calls, _ = line.split(",")
            values = groups[workload, implementation]
            if int(sample) != len(values) or int(calls) != 8388608 or int(ns) <= 0:
                raise RuntimeError(f"invalid sample: {line}")
            values.append(int(ns) / int(calls))
        for key, values in groups.items():
            if len(values) != 12:
                raise RuntimeError(f"incomplete samples for {key}")
            print(f"median_ns_per_call,{','.join(key)},{median(values):.3f}")
            print(f"range_ns_per_call,{','.join(key)},{min(values):.3f},{max(values):.3f}")


if __name__ == "__main__":
    main()
