#!/usr/bin/env python3
"""Build and boot freestanding ARM64 guest probes."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SOURCE = HERE / "kernel.adm"
UART_SOURCE = HERE / "uart.adm"
EMITTER_SOURCE = HERE / "emit_kernel.cr"
LINKER_SCRIPT = HERE / "linker.ld"
BOOT_ASSEMBLY = HERE / "boot.S"
SWIFT_LAUNCHER = HERE / "launcher.swift"
HOST_DEADLINE_SECONDS = 3.0


class ProbeError(RuntimeError):
    pass


def require_tool(name: str) -> str:
    path = shutil.which(name)
    if not path:
        raise ProbeError(f"required tool not found in PATH: {name}")
    return path


def run(command: list[str], *, cwd: Path, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(command, cwd=cwd, env=env, text=True, capture_output=True)
    if result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip() or "no diagnostic output"
        raise ProbeError(f"command failed ({result.returncode}): {' '.join(command)}\n{detail}")
    return result


def build_environment(work: Path) -> dict[str, str]:
    cache = work / "crystal-cache"
    cache.mkdir(exist_ok=True)
    return {
        **os.environ,
        "TMPDIR": str(work),
        "TMP": str(work),
        "TEMP": str(work),
        "CRYSTAL_CACHE_DIR": str(cache),
    }


def image_tools() -> dict[str, str]:
    return {name: require_tool(name) for name in ("llc", "llvm-mc", "llvm-objcopy", "llvm-readelf", "llvm-nm", "ld.lld")}


def build_emitter(work: Path, env: dict[str, str], crystal: str) -> Path:
    if not EMITTER_SOURCE.is_file():
        raise ProbeError(f"emitter source is not present: {EMITTER_SOURCE}")
    executable = work / "emit_kernel"
    binary = Path(crystal).resolve()
    source = binary.parent.parent
    if binary.parent.name == ".build" and (source / "src" / "prelude.cr").is_file():
        env = dict(env)
        env["CRYSTAL_PATH"] = os.pathsep.join((str(source / "lib"), str(source / "src")))
    result = run(
        [crystal, "build", str(EMITTER_SOURCE), "-o", str(executable)],
        cwd=ROOT,
        env=env,
    )
    if result.stdout.strip():
        print(result.stdout.strip())
    if result.stderr.strip():
        print(result.stderr.strip(), file=sys.stderr)
    return executable


def emit_ir(emitter: Path, source: Path, destination: Path) -> None:
    result = subprocess.run([str(emitter), str(source)], text=True, capture_output=True)
    if result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip() or "no diagnostic output"
        raise ProbeError(f"emitter rejected {source.name}: {detail}")
    if not result.stdout.strip():
        raise ProbeError(f"emitter produced empty LLVM IR for {source.name}")
    if "aarch64-none-elf" not in result.stdout or "@kernel_main" not in result.stdout:
        raise ProbeError(f"emitter output for {source.name} misses the freestanding target or entry")
    destination.write_text(result.stdout)


def build_image(
    source: Path,
    label: str,
    emitter: Path,
    work: Path,
    tools: dict[str, str],
    *,
    monitor: bool = False,
) -> Path:
    variant = work / label
    variant.mkdir()
    ir = variant / "kernel.ll"
    kernel_object = variant / "kernel.o"
    boot_object = variant / "boot.o"
    elf = variant / "guest.elf"
    image = variant / "guest.Image"

    emit_ir(emitter, source, ir)
    run(
        [tools["llc"], "-mtriple=aarch64-none-elf", "-filetype=obj", "-o", str(kernel_object), str(ir)],
        cwd=ROOT,
    )
    assembler = [tools["llvm-mc"], "-triple=aarch64-none-elf", "-filetype=obj"]
    if monitor:
        assembler.append("--defsym=ADAMAS_MONITOR=1")
    run([*assembler, "-o", str(boot_object), str(BOOT_ASSEMBLY)], cwd=ROOT)
    run(
        [tools["ld.lld"], "-static", "-nostdlib", "-T", str(LINKER_SCRIPT), "-e", "_image_start", "-o", str(elf), str(boot_object), str(kernel_object)],
        cwd=ROOT,
    )

    headers = run([tools["llvm-readelf"], "-h", "-s", "-r", str(elf)], cwd=ROOT).stdout
    if "Machine:                           AArch64" not in headers and "Machine: AArch64" not in headers:
        raise ProbeError(f"linked ELF is not AArch64:\n{headers}")
    if "Type:                              EXEC" not in headers and "Type: EXEC" not in headers:
        raise ProbeError(f"linked ELF is not a static executable:\n{headers}")
    if "kernel_main" not in headers:
        raise ProbeError("linked ELF does not export kernel_main")
    if "Relocation section" in headers:
        raise ProbeError(f"linked ELF contains unresolved relocations:\n{headers}")
    undefined = run([tools["llvm-nm"], "--undefined-only", str(elf)], cwd=ROOT).stdout.strip()
    if undefined:
        raise ProbeError(f"ELF has unresolved symbols:\n{undefined}")

    run([tools["llvm-objcopy"], "-O", "binary", str(elf), str(image)], cwd=ROOT)
    payload = image.read_bytes()
    if len(payload) < 0x800 + 4 or payload[0x38:0x3C] != b"ARM\x64":
        raise ProbeError("raw image is missing the ARM64 Image header")
    text_offset, image_size, flags = struct.unpack_from("<QQQ", payload, 0x08)
    if text_offset != 0x80000 or flags != 0x0A:
        raise ProbeError(f"unexpected ARM64 Image header values: text_offset={text_offset:#x}, flags={flags:#x}")
    if image_size != len(payload):
        raise ProbeError(f"Image header size {image_size} does not match payload length {len(payload)}")
    digest = hashlib.sha256(payload).hexdigest()
    print(f"BUILT {label}: ELF=AArch64 kernel_main=defined symbols=resolved image_bytes={len(payload)} sha256={digest}")
    return image


class QMPStream:
    def __init__(self, stream) -> None:
        self.stream = stream
        self.pending = bytearray()
        self.messages: list[dict[str, object]] = []
        self.closed = False

    def read_message(self, timeout: float) -> dict[str, object] | None:
        deadline = time.monotonic() + timeout
        while True:
            while b"\n" in self.pending:
                line, _, rest = self.pending.partition(b"\n")
                self.pending = bytearray(rest)
                if line.strip():
                    return json.loads(line.decode("utf-8"))
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return None
            ready, _, _ = select.select([self.stream], [], [], remaining)
            if not ready:
                return None
            chunk = os.read(self.stream.fileno(), 4096)
            if not chunk:
                self.closed = True
                return None
            self.pending.extend(chunk)


def qmp_send(process: subprocess.Popen[bytes], command: dict[str, str]) -> None:
    assert process.stdin is not None
    process.stdin.write((json.dumps(command) + "\r\n").encode("utf-8"))
    process.stdin.flush()


def qmp_wait_response(qmp: QMPStream, command_id: str, timeout: float) -> dict[str, object]:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        message = qmp.read_message(deadline - time.monotonic())
        if message is None:
            break
        if message.get("id") == command_id:
            if "error" in message:
                raise ProbeError(f"QMP command {command_id} failed: {message['error']}")
            return message
        qmp.messages.append(message)
    raise ProbeError(f"QMP command {command_id} did not complete")


def qemu_command(qemu: str, image: Path, serial: str) -> list[str]:
    return [
        qemu,
        "-machine", "virt",
        "-accel", "tcg",
        "-cpu", "cortex-a72",
        "-smp", "1",
        "-m", "256M",
        "-nic", "none",
        "-nodefaults",
        "-display", "none",
        "-serial", serial,
        "-monitor", "none",
        "-no-reboot",
        "-kernel", str(image),
    ]


def qemu_probe(
    image: Path,
    expect_guest_stop: bool,
    label: str,
    work: Path,
    qemu: str,
    expected_serial: bytes | None = None,
) -> None:
    log_path = work / f"qemu-{label}.log"
    serial_path = work / f"qemu-{label}.serial" if expected_serial is not None else None
    serial_argument = f"file:{serial_path}" if serial_path is not None else "none"
    command = [*qemu_command(qemu, image, serial_argument), "-S", "-qmp", "stdio"]
    with log_path.open("wb") as log_file:
        process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log_file)
        try:
            assert process.stdout is not None
            qmp = QMPStream(process.stdout)
            greeting = qmp.read_message(5.0)
            if greeting is None or "QMP" not in greeting:
                raise ProbeError(f"QEMU did not provide a QMP greeting (exit={process.poll()})")
            qmp_send(process, {"execute": "qmp_capabilities", "id": "capabilities"})
            qmp_wait_response(qmp, "capabilities", 5.0)
            qmp_send(process, {"execute": "cont", "id": "continue"})
            qmp_wait_response(qmp, "continue", 5.0)

            resumed_at = time.monotonic()
            deadline = resumed_at + HOST_DEADLINE_SECONDS
            shutdown: dict[str, object] | None = None
            stopped: dict[str, object] | None = None
            while time.monotonic() < deadline:
                message = qmp.messages.pop(0) if qmp.messages else qmp.read_message(deadline - time.monotonic())
                if message is None:
                    if qmp.closed or process.poll() is not None:
                        break
                    continue
                if message.get("event") == "SHUTDOWN":
                    shutdown = message
                    break
                if message.get("event") in ("STOP", "GUEST_PANICKED"):
                    stopped = message
                    break

            alive_at_deadline = process.poll() is None
            deadline_elapsed = time.monotonic() >= deadline
            if expect_guest_stop:
                if shutdown is None:
                    raise ProbeError(f"QEMU {label} image had no guest shutdown event before deadline; exit={process.poll()}")
                data = shutdown.get("data", {})
                if not isinstance(data, dict) or data.get("guest") is not True or data.get("reason") != "guest-shutdown":
                    raise ProbeError(f"QEMU {label} stopped without guest-initiated evidence: {shutdown}")
                print(f"PASS qemu {label}: SHUTDOWN guest=true reason=guest-shutdown")
            else:
                if shutdown is not None:
                    raise ProbeError(f"QEMU wrong-answer image shut down: {shutdown}")
                if stopped is not None:
                    raise ProbeError(f"QEMU wrong-answer image stopped or panicked: {stopped}")
                if not deadline_elapsed or qmp.closed or not alive_at_deadline:
                    raise ProbeError(f"QEMU wrong-answer image exited before host deadline: {process.returncode}")
                qmp_send(process, {"execute": "query-status", "id": "deadline-status"})
                status_message = qmp_wait_response(qmp, "deadline-status", 2.0)
                status = status_message.get("return", {})
                if not isinstance(status, dict) or status.get("running") is not True:
                    raise ProbeError(f"QEMU wrong-answer image was not running at the host deadline: {status_message}")
                if any(message.get("event") in ("STOP", "GUEST_PANICKED") for message in qmp.messages):
                    raise ProbeError(f"QEMU wrong-answer image stopped or panicked by the host deadline: {qmp.messages}")
                print(f"PASS qemu negative: guest stayed live through {HOST_DEADLINE_SECONDS:.0f}s host deadline")
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=2.0)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=2.0)
    diagnostic = log_path.read_text(errors="replace").strip()
    if diagnostic and process.returncode not in (0, -15, -9):
        print(diagnostic[-2000:], file=sys.stderr)
    if expected_serial is not None:
        assert serial_path is not None
        actual_serial = serial_path.read_bytes() if serial_path.is_file() else b""
        if actual_serial != expected_serial:
            raise ProbeError(
                f"QEMU {label} serial mismatch: expected {expected_serial!r}, got {actual_serial!r}"
            )
        print(f"PASS qemu {label}: exact serial bytes {actual_serial!r}")


def build_apple_launcher(work: Path, env: dict[str, str]) -> Path:
    if sys.platform != "darwin":
        raise ProbeError("Apple Virtualization.framework is available only on macOS")
    swiftc = require_tool("swiftc")
    codesign = require_tool("codesign")
    executable = work / "freestanding-vm"
    module_cache = work / "swift-module-cache"
    module_cache.mkdir()
    run(
        [swiftc, "-module-cache-path", str(module_cache), str(SWIFT_LAUNCHER), "-framework", "Virtualization", "-o", str(executable)],
        cwd=ROOT,
        env=env,
    )
    entitlements = work / "virtualization-entitlements.plist"
    entitlements.write_bytes(plistlib.dumps({"com.apple.security.virtualization": True}))
    run([codesign, "--force", "--sign", "-", "--entitlements", str(entitlements), str(executable)], cwd=ROOT)
    run([codesign, "--verify", "--strict", str(executable)], cwd=ROOT)
    return executable


def apple_probe(executable: Path, image: Path, expect_guest_stop: bool, label: str, work: Path) -> None:
    try:
        result = subprocess.run([str(executable), str(image)], text=True, capture_output=True, timeout=10.0)
    except subprocess.TimeoutExpired as error:
        raise ProbeError(f"Apple VM launcher exceeded its 10s outer guard for {label}") from error
    output = result.stdout + result.stderr
    if expect_guest_stop:
        if result.returncode != 0 or "GUEST_DID_STOP" not in output or "VM_STOP_ERROR:" in output or "HOST_TIMEOUT" in output:
            raise ProbeError(f"Apple positive image lacked guest-stop evidence (exit={result.returncode}):\n{output.strip()}")
        print(f"PASS apple {label}: VZVirtualMachineDelegate guestDidStop observed")
    else:
        required = ("HOST_TIMEOUT", "HOST_STOP_COMPLETE")
        if result.returncode != 3 or any(token not in output for token in required) or "GUEST_DID_STOP" in output or "VM_STOP_ERROR:" in output:
            raise ProbeError(f"Apple wrong-answer image did not reach a clean host timeout (exit={result.returncode}):\n{output.strip()}")
        print(f"PASS apple {label}: no guest stop; explicit host timeout and stop observed")


def make_work_area(args: argparse.Namespace):
    if args.artifact_dir:
        work = args.artifact_dir.expanduser().resolve()
        if work.exists():
            raise ProbeError(f"artifact directory must be new: {work}")
        work.mkdir(parents=True)
        return work, None

    preferred = Path("/opt/mldata_ssd")
    temp_root = preferred if preferred.is_dir() and os.access(preferred, os.W_OK) else None
    temporary = tempfile.TemporaryDirectory(prefix="adamas-freestanding-", dir=temp_root)
    return Path(temporary.name), temporary


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--uart", action="store_true", help="run the QEMU PL011 serial probe")
    parser.add_argument("--backend", choices=("all", "qemu", "apple"))
    parser.add_argument("--crystal", default="crystal", help="Crystal compiler executable (default: crystal)")
    parser.add_argument("--artifact-dir", type=Path, help="keep this run's outputs in a new directory")
    args = parser.parse_args()

    try:
        if args.uart and args.backend not in (None, "qemu"):
            raise ProbeError("--uart captures QEMU PL011 output; select --backend qemu")
        selected = (
            ("qemu",)
            if args.uart
            else ("qemu", "apple") if args.backend in (None, "all") else (args.backend,)
        )
        source = UART_SOURCE if args.uart else SOURCE
        work, temporary = make_work_area(args)
        try:
            env = build_environment(work)
            crystal = require_tool(args.crystal)
            tools = image_tools()
            if not source.is_file():
                raise ProbeError(f"source file not found: {source}")
            emitter = build_emitter(work, env, crystal)

            positive_source = source.resolve()
            positive_text = positive_source.read_text()
            old_expression = "challenge + 52" if args.uart else "stored + 1"
            if positive_text.count(old_expression) != 1:
                raise ProbeError(f"positive source must contain exactly one {old_expression!r} for the negative control")
            variant_source = work / ("kernel_uart_variant.adm" if args.uart else "kernel_wrong_answer.adm")
            variant_expression = "challenge + 53" if args.uart else "stored + 2"
            variant_source.write_text(positive_text.replace(old_expression, variant_expression, 1))

            if args.uart:
                images = {
                    "uart": build_image(positive_source, "uart", emitter, work, tools),
                    "uart-variant": build_image(variant_source, "uart-variant", emitter, work, tools),
                }
            else:
                images = {
                    "positive": build_image(positive_source, "positive", emitter, work, tools),
                    "negative": build_image(variant_source, "negative", emitter, work, tools),
                }

            qemu = require_tool("qemu-system-aarch64") if "qemu" in selected else None
            apple_executable = build_apple_launcher(work, env) if "apple" in selected else None
            if args.uart:
                assert qemu is not None
                for label, expected_serial in (("uart", b"AG"), ("uart-variant", b"BH")):
                    qemu_probe(images[label], True, label, work, qemu, expected_serial)
                print("PASS QEMU UART probe: distinct exact serial bytes and guest shutdown for both images")
            else:
                for backend in selected:
                    for label, expect_guest_stop in (("positive", True), ("negative", False)):
                        if backend == "qemu":
                            assert qemu is not None
                            qemu_probe(images[label], expect_guest_stop, label, work, qemu)
                        else:
                            assert apple_executable is not None
                            apple_probe(apple_executable, images[label], expect_guest_stop, label, work)
                print("PASS freestanding guest harness: positive shutdown and wrong-answer timeout on " + ", ".join(selected))
        finally:
            if temporary is not None:
                temporary.cleanup()
            elif args.artifact_dir:
                print(f"ARTIFACTS {args.artifact_dir.expanduser().resolve()}")
        return 0
    except ProbeError as error:
        print(f"FAIL freestanding guest harness: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
