#!/usr/bin/env python3
"""Build and run the interactive freestanding ARM64 serial monitor."""

from __future__ import annotations

import argparse
import os
import select
import subprocess
import sys
import time
from pathlib import Path

from probe import (
    ProbeError,
    build_emitter,
    build_environment,
    build_image,
    image_tools,
    make_work_area,
    qemu_command,
    require_tool,
)


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SOURCE = HERE / "monitor.adm"
GREETING = b"Adamas\r\n"
STARTUP_TIMEOUT = 5.0
RESPONSE_TIMEOUT = 2.0
EXIT_TIMEOUT = 4.0
QUIET_INTERVAL = 0.12


def expect_serial(
    process: subprocess.Popen[bytes], expected: bytes, timeout: float, label: str
) -> bytes:
    if process.stdout is None:
        raise ProbeError("QEMU stdout pipe is unavailable")
    actual = bytearray()
    deadline = time.monotonic() + timeout
    while len(actual) < len(expected):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ProbeError(f"timed out waiting for {label}; received {bytes(actual)!r}")
        ready, _, _ = select.select([process.stdout], [], [], remaining)
        if not ready:
            raise ProbeError(f"timed out waiting for {label}; received {bytes(actual)!r}")
        chunk = os.read(process.stdout.fileno(), len(expected) - len(actual))
        if not chunk:
            raise ProbeError(f"QEMU closed serial output while waiting for {label}; exit={process.poll()}")
        actual.extend(chunk)
    result = bytes(actual)
    if result != expected:
        raise ProbeError(f"{label} mismatch: expected {expected!r}, got {result!r}")
    return result


def require_quiet(process: subprocess.Popen[bytes], duration: float, label: str) -> None:
    if process.stdout is None:
        raise ProbeError("QEMU stdout pipe is unavailable")
    if process.poll() is not None:
        raise ProbeError(f"QEMU exited before {label} (exit={process.returncode})")
    ready, _, _ = select.select([process.stdout], [], [], duration)
    if ready:
        extra = os.read(process.stdout.fileno(), 4096)
        if extra:
            raise ProbeError(f"unexpected serial bytes after {label}: {extra!r}")
        raise ProbeError(f"QEMU closed serial output after {label}; exit={process.poll()}")
    if process.poll() is not None:
        raise ProbeError(f"QEMU exited while waiting after {label} (exit={process.returncode})")


def require_no_trailing_bytes(process: subprocess.Popen[bytes], label: str) -> None:
    if process.stdout is None:
        raise ProbeError("QEMU stdout pipe is unavailable")
    ready, _, _ = select.select([process.stdout], [], [], 0)
    if ready:
        trailing = os.read(process.stdout.fileno(), 4096)
        if trailing:
            raise ProbeError(f"unexpected trailing serial bytes after {label}: {trailing!r}")


def send_byte(process: subprocess.Popen[bytes], value: bytes, expected: bytes) -> None:
    if len(value) != 1:
        raise ProbeError(f"monitor check attempted a non-single-byte input: {value!r}")
    if process.poll() is not None:
        raise ProbeError(f"QEMU exited before input {value!r} (exit={process.returncode})")
    write_serial(process, value)
    actual = expect_serial(process, expected, RESPONSE_TIMEOUT, f"response to {value!r}")
    print(f"PASS input {value!r} -> {actual!r}")
    require_quiet(process, QUIET_INTERVAL, f"response to {value!r}")


def write_serial(process: subprocess.Popen[bytes], value: bytes) -> None:
    if process.stdin is None:
        raise ProbeError("QEMU stdin pipe is unavailable")
    offset = 0
    while offset < len(value):
        try:
            written = os.write(process.stdin.fileno(), value[offset:])
        except OSError as error:
            raise ProbeError(f"QEMU stopped accepting serial input: {error}") from error
        if written <= 0:
            raise ProbeError("QEMU stopped accepting serial input")
        offset += written


def check_monitor(qemu: str, image: Path, work: Path) -> None:
    log_path = work / "qemu-monitor-check.log"
    try:
        _run_monitor_check(qemu, image, log_path)
    except ProbeError as error:
        diagnostic = log_path.read_text(errors="replace").strip() if log_path.is_file() else ""
        if diagnostic:
            raise ProbeError(f"{error}\nQEMU stderr:\n{diagnostic[-2000:]}") from error
        raise


def _run_monitor_check(qemu: str, image: Path, log_path: Path) -> None:
    command = qemu_command(qemu, image, "stdio")
    with log_path.open("wb") as log_file:
        process = subprocess.Popen(
            command,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=log_file,
            bufsize=0,
        )
        try:
            greeting = expect_serial(process, GREETING, STARTUP_TIMEOUT, "guest greeting")
            print(f"PASS exact guest greeting {greeting!r}")
            require_quiet(process, QUIET_INTERVAL, "guest greeting")

            # Ten command bytes fit within the PL011 receive FIFO and verify
            # counter wraparound without relying on line-oriented input.
            write_serial(process, b"c" * 10)
            expected_wrap = b"1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\r\n8\r\n9\r\n0\r\n"
            wrapped_response = expect_serial(process, expected_wrap, RESPONSE_TIMEOUT, "ten-command counter wrap")
            print(f"PASS ten raw c bytes -> {wrapped_response!r}")
            require_quiet(process, QUIET_INTERVAL, "ten-command counter wrap")

            # Distinct successive values demonstrate persistent state, and a
            # reset followed by an increment demonstrates the reset path.
            for byte, response in (
                (b"c", b"1\r\n"),
                (b"c", b"2\r\n"),
                (b"c", b"3\r\n"),
                (b"r", b"0\r\n"),
                (b"c", b"1\r\n"),
                (b"x", b"?\r\n"),
            ):
                send_byte(process, byte, response)

            require_quiet(process, QUIET_INTERVAL * 2, "waiting monitor before quit")
            print("PASS guest remains live and serial-idle before quit")
            write_serial(process, b"q")
            expected_quit = b"Q\r\n"
            quit_response = expect_serial(process, expected_quit, RESPONSE_TIMEOUT, "quit response")
            print(f"PASS input b'q' -> {quit_response!r}")
            try:
                exit_code = process.wait(timeout=EXIT_TIMEOUT)
            except subprocess.TimeoutExpired as error:
                raise ProbeError(f"guest did not exit after its quit response within {EXIT_TIMEOUT:.0f}s") from error
            if exit_code != 0:
                raise ProbeError(f"QEMU did not exit cleanly after guest quit (exit={exit_code})")
            require_no_trailing_bytes(process, "quit response")
            print("PASS QEMU exited cleanly after the guest quit reply")
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=1.5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=1.5)
            if process.stdin is not None:
                process.stdin.close()
            if process.stdout is not None:
                process.stdout.close()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--crystal", default="crystal", help="Crystal compiler executable (default: crystal)")
    parser.add_argument("--artifact-dir", type=Path, help="keep this run's outputs in a new directory")
    parser.add_argument("--check", action="store_true", help="run the bounded serial protocol check instead of an interactive session")
    args = parser.parse_args()

    try:
        if not SOURCE.is_file():
            raise ProbeError(f"monitor source is not present: {SOURCE}")
        work, temporary = make_work_area(args)
        try:
            env = build_environment(work)
            crystal = require_tool(args.crystal)
            tools = image_tools()
            emitter = build_emitter(work, env, crystal)
            image = build_image(SOURCE.resolve(), "monitor", emitter, work, tools, monitor=True)
            qemu = require_tool("qemu-system-aarch64")
            if args.check:
                check_monitor(qemu, image, work)
            else:
                result = subprocess.run(qemu_command(qemu, image, "stdio"), cwd=ROOT)
                if result.returncode != 0:
                    raise ProbeError(f"QEMU interactive session exited with status {result.returncode}")
        finally:
            if temporary is not None:
                temporary.cleanup()
            elif args.artifact_dir:
                print(f"ARTIFACTS {args.artifact_dir.expanduser().resolve()}")
        return 0
    except ProbeError as error:
        print(f"FAIL freestanding serial monitor: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
