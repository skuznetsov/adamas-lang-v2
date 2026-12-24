#!/usr/bin/env python3
import argparse
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def run(args, **kwargs):
    return subprocess.run([str(x) for x in args], check=True, text=True, **kwargs)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--update", action="store_true", help="measure a field update and its returned value")
    update = parser.parse_args().update
    with tempfile.TemporaryDirectory(prefix="field-access-") as tmp:
        out = Path(tmp)
        env = os.environ.copy()
        env["CRYSTAL_CACHE_DIR"] = str(out / "cache")
        manifest = Path(env.get("ADAMAS_TEST_TOOLCHAIN_MANIFEST", ROOT / "tools/native/toolchain-manifest.json"))
        document = json.loads(manifest.read_text())
        document["native_instance_runtime"]["profile_id"] = (
            "bdwgc-8.2.12-hybrid-stack-v1" if update else "bdwgc-8.2.12-hybrid-arc-v1"
        )
        env["ADAMAS_FIELD_UPDATE"] = "1" if update else "0"
        profile = out / "manifest.json"
        profile.write_text(json.dumps(document))
        driver = out / "compile"
        run([env["ADAMAS_CRYSTAL"], "build", "--no-debug", HERE / "compile.cr", "-o", driver], env=env)
        emitted = out / "emitted.o"
        env["ADAMAS_FIELD_OBJECT"] = str(emitted)
        fixture = "instance-stack-update" if update else "instance-bridge-thread-publication"
        run([driver, ROOT / "spec/native/fixtures" / fixture, out / "product", profile], env=env)
        obj = out / "adamas.o"
        llc = Path(document["tools"]["llc"]["path"])
        objcopy = llc.with_name("llvm-objcopy")
        run(["rustc", "-vV"])
        print(run([llc, "--version"], capture_output=True).stdout.splitlines()[0], flush=True)
        run([objcopy, "--redefine-sym", "_main=_adamas_fixture_main", emitted, obj])
        rust = out / "rust.o"
        run(["rustc", "--edition=2021", "--crate-type=lib", "--emit=obj", "-C", "opt-level=2",
             "-C", "overflow-checks=off", "-C", "panic=abort", "-C", "lto=off", HERE / "leaf.rs", "-o", rust])
        objdump = llc.with_name("llvm-objdump")
        suffix = "update" if update else "bump"
        for file, symbol in ((obj, "_adamas_" + suffix), (rust, "_rust_" + suffix)):
            listing = run([objdump, "--disassemble", "--disassemble-symbols=" + symbol, file],
                          capture_output=True).stdout
            if f"<{symbol}>:" not in listing:
                raise RuntimeError(f"missing disassembly of {symbol}")
            print(listing, end="")
        exe = out / "measure"
        flags = ["-DFIELD_UPDATE"] if update else []
        run([document["tools"]["clang"]["path"], "-O2", "-fno-lto", "-Wall", "-Wextra",
             "-Werror", *flags, HERE / "harness.c", obj, rust, "-o", exe])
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
