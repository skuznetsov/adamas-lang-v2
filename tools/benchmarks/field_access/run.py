#!/usr/bin/env python3
import json
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def run(args, **kwargs):
    return subprocess.run([str(x) for x in args], check=True, text=True, **kwargs)


def main():
    with tempfile.TemporaryDirectory(prefix="field-access-") as tmp:
        out = Path(tmp)
        env = os.environ.copy()
        env["CRYSTAL_CACHE_DIR"] = str(out / "cache")
        manifest = Path(env.get("ADAMAS_TEST_TOOLCHAIN_MANIFEST", ROOT / "tools/native/toolchain-manifest.json"))
        document = json.loads(manifest.read_text())
        document["native_instance_runtime"]["profile_id"] = "bdwgc-8.2.12-hybrid-arc-v1"
        profile = out / "manifest.json"
        profile.write_text(json.dumps(document))
        driver = out / "compile"
        run([env["ADAMAS_CRYSTAL"], "build", "--no-debug", HERE / "compile.cr", "-o", driver], env=env)
        emitted = out / "emitted.o"
        env["ADAMAS_FIELD_OBJECT"] = str(emitted)
        run([driver, ROOT / "spec/native/fixtures/instance-bridge-thread-publication", out / "product", profile], env=env)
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
        for file, symbol in ((obj, "_adamas_bump"), (rust, "_rust_bump")):
            listing = run([objdump, "--disassemble", "--disassemble-symbols=" + symbol, file],
                          capture_output=True).stdout
            if f"<{symbol}>:" not in listing:
                raise RuntimeError(f"missing disassembly of {symbol}")
            print(listing, end="")
        exe = out / "measure"
        run([document["tools"]["clang"]["path"], "-O2", "-fno-lto", "-Wall", "-Wextra",
             "-Werror", HERE / "harness.c", obj, rust, "-o", exe])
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
            if len(values) != 9:
                raise RuntimeError(f"incomplete samples for {key}")
            print(f"median_ns_per_call,{','.join(key)},{sorted(values)[len(values)//2]:.3f}")


if __name__ == "__main__":
    main()
