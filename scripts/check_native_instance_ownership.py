#!/usr/bin/env python3
"""Run bounded ASan checks on ProductCompiler's emitted native instance IR."""

import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DRIVER = ROOT / "tools/benchmarks/graph_lifetime/compile.cr"
FIXTURES = ROOT / "spec/native/fixtures"
CASES = (
    ("stack-cycle", "stack", ("elided",), "17\n17\n12\n38\n13\n72\n"),
    ("stack-recursive-update", "stack", ("elided",),
     "11\n31\n21\n37\n32\n42\n37\n23\n23\n14\n11\n15\n"),
    ("bridge-recursive-retention", "stack", ("elided",), "37\n72\n"),
    ("stack-joined", "stack", ("elided",), "17\n17\n38\n13\n40\n15\n"),
    ("stack-joined-factories", "stack", ("elided",), "10\n17\n17\n38\n17\n12\n13\n"),
    ("bridge-invocation-identity", "stack", ("elided",), "17\n17\n72\n12\n"),
    ("bridge-thread-forward", "stack", ("elided",), "17\n12\n"),
    ("stack-forwarded-locals", "stack", ("elided",),
     "33\n21\n12\n121\n112\n17\n140\n43\n43\n10\n48\n12\n21\n"),
    ("stack-other-class", "stack", ("elided",), "31\n140\n57\n142\n51\n41\n1020\n10\n20\n"),
    ("stack-nested-calls", "stack", ("elided",), "142\n73\n10\n12\n34\n10\n50\n"),
    ("stack-linked-classes", "stack", ("elided",), "142\n51\n5\n265\n370\n3\n20\n30\n"),
    ("stack-built-graphs", "stack", ("elided",), "142\n73\n31\n21\n75\n16\n320\n20\n"),
    ("stack-borrowed-links", "stack", ("elided",), "120\n23\n123\n140\n62\n323\n1023\n1040\n2023\n2023\n3023\n3004\n4003\n4023\n5004\n5023\n6060\n6023\n6010\n7023\n8005\n8\n2\n23\n40\n"),
    ("stack-factory-links", "stack", ("elided",),
     "101\n105\n105\n8\n9\n30\n10\n30\n10\n3\n11\n3\n4\n202\n60\n67\n50\n67\n68\n203\n"),
    ("stack-factory-graphs", "stack", ("elided",),
     "21\n31\n7\n32\n3\n21\n32\n40\n50\n3\n50\n11\n12\n73\n73\n36\n36\n80\n14\n50\n"),
    ("factory-inputs", "stack", ("elided",), "1\n11\n5\n21\n3\n2147483647\n4\n42\n0\n52\n"),
    ("linked-reads", "stack", ("elided",), "105\n7\n9\n8\n9\n203\n5\n6\n34\n9\n2147483647\n1\n"),
    ("method-inputs", "stack", ("elided",), "3\n60\n50\n60\n35\n45\n202\n201\n202\n201\n"),
    ("array-fields", "stack", ("elided",),
     "0\n107\n107\n107\n0\n0\n63\n0\n9\n8\n7\n0\n9\n18\n528\n21\n3\n101\n101\n"),
    ("method-loops", "stack", ("elided",),
     "0\n55\n56\n-980107325\n21\n1071\n1000\n1135\n1003\n1003\n27\n50\n5\n244\n2\n7\n38\n-980107325\n"),
    ("scalar-factories", "stack", ("elided",),
     "46\n70\n5\n80\n42\n31\n32\n1\n11\n5\n21\n6\n107\n0\n100\n0\n100\n23\n0\n"),
    ("stack-factory-calls", "stack", ("elided",), "21\n30\n9\n41\n3\n11\n104\n105\n13\n64\n21\n50\n3\n71\n"),
    ("stack-forwarded-arguments", "stack", ("elided",), "21\n33\n144\n15\n63\n31\n-6\n-4\n-2\n21\n10\n50\n"),
    ("stack-computed-arguments", "stack", ("elided",),
     "145\n-17\n190\n-2147483645\n18\n139\n37\n1075\n123\n31\n-6\n-4\n-2\n31\n50\n"),
    ("stack-constructor-arguments", "stack", ("elided",),
     "-40\n8\n-5\n-2147483645\n-86\n25\n27\n14\n215\n204\n14\n-52\n60\n-17\n-23\n7\n80\n-30\n61\n-5\n74\n1\n"),
    ("stack-method-factories", "stack", ("elided",), "12\n12\n5\n206\n77\n40\n42\n2\n205\n94\n81\n82\n50\n209\n"),
    ("stack-nested-factories", "stack", ("elided",),
     "167\n172\n94\n2\n50\n121\n5\n204\n124\n4\n50\n74\n7\n206\n77\n170\n"),
    ("stack-pure-holders", "stack", ("elided",), "120\n23\n123\n233\n341\n451\n504\n550\n604\n623\n61\n23\n"),
    ("stack-update", "stack", ("elided",), "-2147483648\n-2147483646\n-2147483642\n107\n"),
    ("method-stack", "stack", ("elided",), "11\n21\n-2147483648\n"),
    ("bridge-method-allocation", "stack", ("elided",), "12\n38\n24\n"),
    ("caller-self", "stack", ("elided",), "17\n11\n22\n23\n24\n"),
    ("bridge-factory-inline-references", "stack", ("elided",), "12\n39\n23\n44\n51\n43\n36\n"),
    ("bridge-factory-computed-arguments", "stack", ("elided",), "0\n22\n16\n13\n12\n13\n17\n"),
    ("bridge-independent-factories", "stack", ("elided",),
     "17\n12\n75\n72\n15\n11\n11\n72\n13\n14\n11\n"),
    ("bridge-repeated-choice", "stack", ("elided",), "12\n72\n72\n13\n13\n73\n100\n"),
    ("bridge-selected-factory", "stack", ("elided",), "29\n29\n12\n72\n23\n13\n74\n"),
    ("bridge-field-sequence", "stack", ("elided",), "16\n10\n18\n20\n"),
    ("bridge-field-flow", "stack", ("elided",), "91\n17\n12\n38\n12\n17\n13\n39\n"),
    ("bridge-field-calls", "stack", ("elided",), "13\n-4\n40\n40\n6\n42\n"),
    ("nested-update", "hybrid", ("counted", "elided"), "13\n-1\n3\n"),
    ("bridge-local-graphs", "stack", ("elided",), "34\n11\n"),
    ("bridge-local-paths", "stack", ("elided",), "41\n11\n"),
    ("bridge-local-links", "stack", ("elided",), "13\n-12\n38\n72\n39\n74\n"),
    ("bridge-mixed-locals", "stack", ("elided",), "10\n16\n"),
    ("bridge-proof-order", "stack", ("elided",), "22\n32\n22\n32\n17\n62\n"),
    ("bridge-local-choice", "stack", ("elided",), "24\n11\n"),
    ("bridge-local-branches", "stack", ("elided",), "24\n11\n"),
    ("heap-update", "hybrid", ("counted", "elided"),
     "-2147483648\n-2147483646\n-2147483643\n-2147483642\n-2147483637\n107\n"),
    ("arc-graph", "hybrid", ("counted", "elided"), "18\n19\n"),
    ("bridge-thread-publication", "hybrid", ("counted", "elided"), "38\n13\n"),
    ("arc-forwarding", "hybrid", ("counted", "elided"), "38\n13\n"),
)
ASAN_OPTIONS = ("detect_leaks=0:allow_user_poisoning=1:"
                "halt_on_error=1:abort_on_error=0:symbolize=0:exitcode=72")


def run(args, env, timeout=180, expected_exit=0):
    command = [str(arg) for arg in args]
    try:
        result = subprocess.run(command, capture_output=True, text=True, env=env,
                                timeout=timeout, cwd=ROOT)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise RuntimeError(f"{shlex.join(command)}: {error}") from error
    if result.returncode != expected_exit:
        raise RuntimeError(f"{shlex.join(command)} exited {result.returncode}, expected {expected_exit}\n"
                           f"{result.stdout[-2000:]}{result.stderr[-4000:]}")
    return result


def check_output(executable, expected, env):
    result = run([executable], env)
    if result.stdout != expected or result.stderr:
        raise RuntimeError(f"{executable}: expected {expected!r}, got "
                           f"{result.stdout!r}, stderr {result.stderr[-4000:]!r}")


def instrument(out, key, ir, tools, sdk, env):
    definitions = len(re.findall(r"^define\b", ir, re.MULTILINE))
    ir, marked = re.subn(r"^(define [^\n]+) \{$", r"\1 sanitize_address {", ir,
                         flags=re.MULTILINE)
    if definitions < 2 or marked != definitions:
        raise RuntimeError(f"{key}: marked {marked} of {definitions} definitions")
    marked_path = out / f"{key}.marked.ll"
    checked_path = out / f"{key}.checked.ll"
    marked_path.write_text(ir)
    # Check each access, including constant offsets within a stack object.
    run([tools["opt"], "-S", "-asan-opt-same-temp=false", "-asan-use-stack-safety=false",
         "-asan-use-after-return=always",
         "-passes=asan,verify",
         marked_path, "-o", checked_path], env)
    checked = checked_path.read_text()
    loads = len(re.findall(r"call void @__asan_report_load", checked))
    stores = len(re.findall(r"call void @__asan_report_store", checked))
    if not loads or not stores:
        raise RuntimeError(f"{key}: missing ASan load/store reports ({loads}, {stores})")
    obj = out / f"{key}.asan.o"
    instrumented = out / f"{key}.asan"
    run([tools["llc"], "-O=0", "-filetype=obj", checked_path, "-o", obj], env)
    run([tools["clang"], "-isysroot", sdk, "-fsanitize=address", obj, "-o", instrumented], env)
    print(f"{key} definitions={marked} asan_loads={loads} asan_stores={stores}", flush=True)
    return instrumented


def check_poison(out, key, tools, sdk, env, boundary, target, size, access="READ",
                 *, poison_size=8, expect_stack=False, thread="T0"):
    ir = (out / f"{key}.ll").read_text()
    if ir.count(boundary) != 1:
        raise RuntimeError(f"{key}: missing or ambiguous poison location")
    poison = f"  call void @__asan_poison_memory_region(ptr {target}, i64 {poison_size})\n"
    ir = ir.replace(boundary, boundary + poison)
    ir += "\ndeclare void @__asan_poison_memory_region(ptr, i64)\n"
    probe = instrument(out, f"{key}-poisoned", ir, tools, sdk, env)
    result = run([probe], dict(env, ASAN_OPTIONS=ASAN_OPTIONS), expected_exit=72)
    stack_address = "is located in stack of thread T0" in result.stderr
    if (result.stdout or "ERROR: AddressSanitizer: use-after-poison" not in result.stderr
            or not re.search(rf"{access} of size {size} at \S+ thread {thread}\b", result.stderr)
            or (expect_stack and not stack_address)):
        raise RuntimeError(f"{key}: unexpected poison result: {result.stdout!r} {result.stderr[:1500]}")
    location = " on stack" if stack_address else ""
    print(f"{key} detected the invalid {size}-byte {access.lower()}{location}", flush=True)


def check_retained_multisite_factory_child(out, tools, sdk, env):
    key = "bridge-selected-factory-elided"
    ir = (out / f"{key}.ll").read_text()
    calls = list(re.finditer(
        r"^  (%value_\d+ = call ptr @\w+\([^\n]*, ptr %factory_result_\d+, "
        r"ptr (%factory_result_\d+_1)\))\n",
        ir, re.MULTILINE))
    if len(calls) != 2:
        raise RuntimeError(f"{key}: expected two unique calls with caller-owned site pairs")

    call = calls[1]
    retained_child = call[2]
    allocations = list(re.finditer(
        rf"^  {re.escape(retained_child)} = alloca i8, i64 (\d+), align 8\n",
        ir, re.MULTILINE))
    if len(allocations) != 1:
        raise RuntimeError(f"{key}: selected factory child has no caller entry alloca")

    check_poison(out, key, tools, sdk, env, call[0], retained_child, 8,
                 poison_size=int(allocations[0][1]), expect_stack=True)


def check_expired_frame(out, tools, sdk, env):
    # Deliberately publish a method-local address in the test copy only.
    # The caller reads it before its first output, after the method returns.
    key = "bridge-local-graphs-elided"
    ir = (out / f"{key}.ll").read_text()
    method = re.search(r"^define internal i32 @(\w+)\([^\n]+\) \{\nentry:\n"
                       r"  (%value_\d+) = alloca i8, i64 16, align 8\n", ir, re.MULTILINE)
    if not method:
        raise RuntimeError(f"{key}: missing method-local graph")
    call = re.search(rf"^  %value_\d+ = call i32 @{method[1]}\(ptr %\w+, i32 10\)\n",
                     ir, re.MULTILINE)
    if not call or call.start() < ir.index("define i32 @main()"):
        raise RuntimeError(f"{key}: missing graph call in main")
    ir = ir.replace(method[0], method[0] + f"  store ptr {method[2]}, ptr @expired\n", 1)
    ir = ir.replace(call[0], call[0] + "  %expired = load ptr, ptr @expired\n"
                    "  %invalid = load volatile i32, ptr %expired, align 4\n", 1)
    ir += "\n@expired = internal global ptr null, align 8\n"
    probe = instrument(out, f"{key}-expired", ir, tools, sdk, env)
    result = run([probe], dict(env, ASAN_OPTIONS=ASAN_OPTIONS), expected_exit=72)
    if (result.stdout or "ERROR: AddressSanitizer: stack-use-after-return" not in result.stderr
            or "READ of size 4 " not in result.stderr):
        raise RuntimeError(f"{key}: unexpected escape result: {result.stdout!r} {result.stderr[:1500]}")
    print(f"{key} detected a read after the method returned", flush=True)


def check_borrowed_private_local_read(out, tools, sdk, env):
    # Poison the borrowed Payload after a private Holder stores its pointer;
    # the following projected getter must reach a 4-byte field read.
    key = "bridge-local-links-elided"
    ir = (out / f"{key}.ll").read_text()
    method = re.search(
        r"^define internal i32 @(\w+)\(ptr %\w+, ptr (%\w+)(?:, i32 %\w+)+\) \{\n"
        r"(?P<body>.*?)^\}", ir, re.MULTILINE | re.DOTALL)
    if not method:
        raise RuntimeError(f"{key}: missing private method with a borrowed reference formal")
    body = method["body"]
    borrowed = method[2]
    link_store = re.search(
        rf"^  store ptr {re.escape(borrowed)}, ptr %constructor_field_method_\w+, align 8\n",
        body, re.MULTILINE)
    if not link_store or not re.search(
            r"^  (%\w+) = call ptr @\w+\(ptr %\w+, i32 0\)\n"
            r"^  %\w+ = call i32 @\w+\(ptr \1, i32 2\)\n",
            body[link_store.end():] if link_store else "", re.MULTILINE):
        raise RuntimeError(f"{key}: missing private borrow store followed by its Payload read")
    check_poison(out, key, tools, sdk, env, link_store[0], borrowed, 4,
                 poison_size=8, expect_stack=True)


def check_joined_factory_result(out, tools, sdk, env):
    # Poison the captured factory result just before creating the worker.
    # Main does not touch it again until join, so only the worker can fault.
    key = "stack-joined-factories-elided"
    ir = (out / f"{key}.ll").read_text()
    capture = re.search(r"^  store ptr (%factory_result_\d+|%value_\d+), "
                        r"ptr %worker_context_receiver_slot, align 8\n", ir, re.MULTILINE)
    if not capture:
        raise RuntimeError(f"{key}: the worker does not capture a factory result")
    check_poison(out, key, tools, sdk, env, capture[0], capture[1], 8,
                 poison_size=24, expect_stack=True, thread="T1")


def check_recursive_store(out, tools, sdk, env):
    # Main calls a method with no store of its own. Only the method that it
    # reaches by a tail call writes to the holder.
    key = "bridge-recursive-retention-elided"
    ir = (out / f"{key}.ll").read_text()
    call = re.search(r"^([^\n]+\n)  %value_\d+ = call i32 @(\w+)\(ptr (%\w+), ptr %\w+, i32 3\)\n",
                     ir, re.MULTILINE)
    body = call and re.search(rf"^define internal i32 @{call[2]}\([^\n]*\{{\n(.*?)^\}}",
                              ir, re.MULTILINE | re.DOTALL)
    if not body or "store " in body[1] or "tail call i32 @" not in body[1]:
        raise RuntimeError(f"{key}: missing recursive call without a direct store")
    check_poison(out, key, tools, sdk, env, call[1], call[3], 8, access="WRITE",
                 poison_size=16, expect_stack=True)


def check_case(out, driver, manifests, tools, sdk, env, fixture, profile, mode, expected):
    key = f"{fixture}-{mode}"
    raw = out / f"{key}.ll"
    executable = run([driver, FIXTURES / f"instance-{fixture}", out / key,
                      manifests[profile], mode, out / f"{key}.o", raw], env).stdout.strip()
    check_output(executable, expected, env)
    ir = raw.read_text()
    instrumented = instrument(out, key, ir, tools, sdk, env)
    check_output(instrumented, expected, dict(env, ASAN_OPTIONS=ASAN_OPTIONS))


def main():
    manifest_path = Path(os.environ.get("ADAMAS_TEST_TOOLCHAIN_MANIFEST",
                                         ROOT / "tools/native/toolchain-manifest.json"))
    document = json.loads(manifest_path.read_text())
    tools = {name: document["tools"][name]["path"] for name in ("opt", "llc", "clang")}
    sdk = document["sdk"]["path"]
    crystal_setting = os.environ.get("ADAMAS_CRYSTAL")
    if not crystal_setting:
        raise RuntimeError("set ADAMAS_CRYSTAL to the pinned Crystal executable")
    crystal = Path(crystal_setting).resolve()
    pin = crystal.parent.parent
    with tempfile.TemporaryDirectory(prefix="native-instance-asan-") as directory:
        out = Path(directory)
        env = {
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": str(out),
            "TMPDIR": str(out),
            "TMP": str(out),
            "TEMP": str(out),
            "XDG_CACHE_HOME": str(out / "cache"),
            "CRYSTAL_CACHE_DIR": str(out / "cache"),
            "CRYSTAL_PATH": f"{pin}/lib:{pin}/src",
            "DEVELOPER_DIR": document["sdk"]["developer_dir"],
            "SDKROOT": sdk,
            "LANG": "C",
            "LC_ALL": "C",
            "ADAMAS_TEST_TOOLCHAIN_MANIFEST": str(manifest_path.resolve()),
            "ADAMAS_TEST_ROOT": str(out / "runs"),
        }
        manifests = {}
        for name, profile in (("hybrid", "bdwgc-8.2.12-hybrid-arc-v1"),
                              ("stack", "bdwgc-8.2.12-hybrid-stack-v1")):
            document["native_instance_runtime"]["profile_id"] = profile
            manifests[name] = out / f"{name}.json"
            manifests[name].write_text(json.dumps(document))
        driver = out / "compile"
        # The Crystal driver needs the host's pkg-config and library paths.
        # Keep the product and sanitizer runs on the restricted tool path.
        build_env = dict(env)
        for name in ("PATH", "LIBRARY_PATH", "PKG_CONFIG_PATH", "CRYSTAL_LIBRARY_PATH"):
            if name in os.environ:
                build_env[name] = os.environ[name]
        run([crystal, "build", "--no-debug", DRIVER, "-o", driver], build_env, timeout=600)
        for fixture, profile, modes, expected in CASES:
            for mode in modes:
                check_case(out, driver, manifests, tools, sdk, env, fixture, profile, mode, expected)
        # Both holders have died. A saved getter result still borrows the child.
        check_poison(out, "arc-graph-elided", tools, sdk, env,
                     "  call void @free(ptr %allocated_2)\n", "%allocated_0", 4)
        # The first getter follows this initialized self link on the stack.
        check_poison(out, "stack-cycle-elided", tools, sdk, env,
                     "  store ptr %allocated_3, ptr %constructor_field_3_1, align 8\n",
                     "%constructor_field_3_1", 8)
        # Poison after the load and addition, just before the receiver store.
        check_poison(out, "stack-update-elided", tools, sdk, env,
                     "  %value_3 = add i32 %value_2, %argument\n", "%receiver", 4, "WRITE")
        check_borrowed_private_local_read(out, tools, sdk, env)
        # The first field shares the header's eight-byte shadow granule.
        key = "method-stack-elided"
        method = (out / f"{key}.ll").read_text()
        header = re.search(r"^  store i32 0, ptr (%header_method_\d+), align 4\n",
                           method, re.MULTILINE)
        if not header:
            raise RuntimeError(f"{key}: missing method object header")
        check_poison(out, key, tools, sdk, env, header[0], header[1], 4, "WRITE")
        check_expired_frame(out, tools, sdk, env)
        # The first result must still be read from its own live storage after
        # the second factory call. Poison only that first object in this copy.
        key = "bridge-method-allocation-elided"
        ir = (out / f"{key}.ll").read_text()
        calls = list(re.finditer(r"^  call void @instance_method_\d+\(ptr %\w+, i32 \d+, "
                                 r"ptr (%factory_result_\d+)\)\n", ir, re.MULTILINE))
        if len(calls) != 2 or calls[0][1] == calls[1][1]:
            raise RuntimeError(f"{key}: expected two distinct caller-owned results")
        check_poison(out, key, tools, sdk, env, calls[1][0], calls[0][1], 4)
        # Poison the caller-owned self edge in the factory. Its first
        # read is through a getter in main, after the factory has returned.
        key = "caller-self-elided"
        ir = (out / f"{key}.ll").read_text()
        link = re.search(r"^  store ptr %result_storage, ptr (%constructor_field_method_\d+_1), align 8\n",
                         ir, re.MULTILINE)
        if not link:
            raise RuntimeError(f"{key}: missing caller-owned self link")
        check_poison(out, key, tools, sdk, env, link[0], link[1], 8)
        # The first argument snapshots the original child before the second
        # argument replaces it. Poison only that original object after the
        # outer factory has stored the snapshot. Its first read is in main.
        key = "bridge-factory-inline-references-elided"
        ir = (out / f"{key}.ll").read_text()
        call = re.search(r"^  call void @instance_method_\d+\(ptr %allocated_\d+, ptr %value_\d+, "
                         r"i32 %value_\d+, ptr %factory_result_\d+, ptr %factory_result_\d+\)\n",
                         ir, re.MULTILINE)
        if not call or "  %allocated_0 = alloca i8, i64 8, align 8\n" not in ir:
            raise RuntimeError(f"{key}: missing saved child or mixed factory call")
        check_poison(out, key, tools, sdk, env, call[0], "%allocated_0", 4)
        check_retained_multisite_factory_child(out, tools, sdk, env)
        check_joined_factory_result(out, tools, sdk, env)
        check_recursive_store(out, tools, sdk, env)
    count = sum(len(modes) for _, _, modes, _ in CASES)
    print(f"Native instance ownership ASan checks passed ({count} cases, 12 negative controls).")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError, KeyError) as error:
        print(f"native instance ownership check failed: {error}", file=sys.stderr)
        sys.exit(1)
