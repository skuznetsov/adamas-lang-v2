# Freestanding ARM64 kernel experiment

The first Adamas ARM64 guest is verified on Apple Virtualization and QEMU
for the single-entry scalar contract below.

## Build and boot contract

- The compiler accepts one `.adm` unit whose sole top-level statement is
  `def kernel_main(challenge : Int32) : Int32`. It uses the existing parser,
  scalar lowerer and LLVM function emitter. The usual parser and scalar
  diagnostics apply.
- The ARM64 ELF symbol `kernel_main` takes the challenge in `w0` and the
  address of an aligned four-byte result slot in `x1`. The low bit of the
  returned `w0` reports checked arithmetic overflow. On success, the
  function writes the result into the caller's slot.
- The assembly entry reserves a stack, initializes the slot with a sentinel
  before each call and verifies two distinct answers read back from RAM. A
  successful pair issues `PSCI SYSTEM_OFF`. An overflow or wrong answer
  leaves the guest waiting for the host timeout.
- Build a static `aarch64-none-elf` ELF with the function symbol, and package
  its file-backed payload as a raw ARM64 `Image`. A small Swift launcher loads
  it through `VZLinuxBootLoader`. QEMU `virt` loads the same image with TCG.
  [ARM64 Image boot contract](https://docs.kernel.org/arch/arm64/booting.html)
- The Swift launcher uses the Apple virtualization stack directly. The
  `apple/container` OCI path expects its own guest init service over vsock.
  [Apple Containerization design](https://github.com/apple/containerization#design)

## Run the experiment

From the repository root, use Crystal, the LLVM tools (`llc`, `llvm-mc`,
`llvm-objcopy`, `llvm-readelf`, `llvm-nm` and `ld.lld`), and
`qemu-system-aarch64` from `PATH`. The Apple runner also needs Apple Silicon,
`swiftc`, `codesign` and the Virtualization framework. It signs the local
launcher with the virtualization entitlement. The two guests boot with
one vCPU and 256 MiB RAM, with no attached disk or network interface.

```sh
python3 tools/freestanding/probe.py
```

Use `--backend qemu` or `--backend apple` to select one runner and
`--crystal PATH` to select the compiler. Pass `--artifact-dir` with a new
directory to keep the LLVM IR, ELF with symbols and raw image. The following
commands keep the files on the development host's external SSD.

```sh
python3 tools/freestanding/probe.py --artifact-dir /opt/mldata_ssd/adamas-kernel-probe
cd /opt/mldata_ssd/adamas-kernel-probe/positive
qemu-system-aarch64 -machine virt -accel tcg -cpu cortex-a57 -m 256M -smp 1 \
  -nodefaults -display none -nic none -kernel guest.Image \
  -S -gdb unix:gdb.sock,server=on,wait=off
```

In another terminal, start `lldb /opt/mldata_ssd/adamas-kernel-probe/positive/guest.elf`.
QEMU `virt` loads this image at `0x40080000`. Set the symbol slide before
resuming the guest:

```text
target modules load --file guest.elf --slide 0x40080000
process connect --plugin gdb-remote unix-connect:///opt/mldata_ssd/adamas-kernel-probe/positive/gdb.sock
breakpoint set --name kernel_main
continue
register read x0 x1 lr pc
memory read --format x --size 4 --count 1 $x1
breakpoint set --address `$lr` --one-shot true
continue
register read x0
memory read --format x --size 4 --count 1 $x1
```

At the first call, expect `x0=13` and the sentinel `0x5a5a` at `x1`.
After the return, expect `w0 & 1 == 0` and `0x28` in the slot. Disable the
symbol breakpoint and detach to let the second call and shutdown finish.

## Refusals and next boundary

Refuse extra top-level statements, dependencies, a different entry signature,
and bodies outside the existing scalar lowerer. Resolve every runtime symbol
at static link time. Source-level debug information, pointer syntax,
allocators, interrupts and non-UART devices each need their own probes.

## UART on QEMU virt

The UART slice is admitted on QEMU virt with TCG.

The first I/O slice uses the existing ARM64 boot entry and QEMU's PL011.
The experimental freestanding compiler alone admits
`mmio_read32(address)` and `mmio_write32(address, value)`. An address is
a nonnegative, four-byte-aligned Int32 literal. A read returns the register
bits as Int32. A write takes an Int32 expression and has no value. LLVM
lowers each operation to a volatile, aligned 32-bit access. The slice
does not define general pointers, dynamic addresses, device memory
attributes with the MMU enabled, or ordering for DMA.

The Adamas driver initializes the UART, reads its control register, and
writes a byte derived from each boot challenge. The test runs the driver's
source and a variant with a changed byte expression through the same boot
and host capture. Both must shut down on their own. The raw serial stream
must show the distinct expected bytes for each image. [QEMU virt device
model](https://www.qemu.org/docs/master/system/arm/virt.html#supported-devices)

Run `python3 tools/freestanding/probe.py --uart` for the serial witness.
The compiler specs must refuse malformed accesses and keep the intrinsic
names outside hosted lowering. Run the existing two-image boot probe on
Apple Virtualization and QEMU and the scalar/compiler guards for regression
coverage. Reverting the UART slice restores the previous surface.

With Crystal 1.21.1 and QEMU 11.1.3, the images produced exactly `AG` and
`BH`. QMP reported guest-initiated shutdown for both. Enabling the receiver
in the written control register while keeping the comparison unchanged
produced `0d 13` (hex). The verifier rejected this variant when given the
original expected bytes. The two-image boot regression passed on Apple
Virtualization and QEMU/TCG. Focused compiler, scalar-emission-plan,
pointer-refusal and common-lib grammar specs passed 45 examples.

## Interactive serial monitor

The interactive kernel targets QEMU virt with TCG. Boot calls the existing
Adamas entry once. The guest writes a greeting, then polls the
PL011 receive-empty flag and processes one byte at a time. The freestanding
scalar emitter admits `Int32 & Int32` with an LLVM `and i32` so the guest can
test the flag independently of other status bits. The same mask operation
extracts the received byte from the data register.

The guest owns the counter and command dispatch. The response to `c` is the
counter incremented modulo ten, `r` resets it to zero, `q` replies with `Q`
and returns success to the existing PSCI shutdown path. Other bytes produce
`?`. Each response ends in CRLF. This slice uses polling on one vCPU.
Physical-page allocation and timer interrupts need their own probes.

From a terminal in the repository root, run the monitor and press `c`,
`r`, or `q` without Enter. The optional `--crystal PATH` and
`--artifact-dir DIR` arguments work as in the boot probe.

```sh
python3 tools/freestanding/monitor.py
```

Run `python3 tools/freestanding/monitor.py --check` for the repeatable
test. The serial host must observe the exact guest greeting, silence
before input, ordered replies to a ten-byte burst with counter wrap,
single-key replies with counter persistence and reset, and a clean exit
only after `q`. A change to the increment in the guest source must fail the
transcript check. The UART and two-image boot probes cover the prior paths.
Reverting the monitor slice restores the UART-only experiment.

With Crystal 1.21.1 and QEMU 11.1.3, the static AArch64 image emitted the
greeting, processed ten raw `c` bytes as `1` through `9` then `0`, and
answered the individual counter, reset and unknown commands. It stayed
live while waiting for input and exited with status zero after `Q\r\n`.
The same check rejected a guest whose increment changed from one to two
at the first counter reply. The default launcher also processed raw
keystrokes without Enter on a terminal.

The UART and original QEMU and Apple boot controls passed. The pinned
compiler, hosted native, function, scalar-emission-plan, pointer and
shift refusal, and common-lib grammar specs passed 110 examples in a
disposable tree with the manifest's system linker hash refreshed there.
Rerun the monitor after changes to its source, the entry ABI, the
freestanding lowerer or emitter, the serial host, or QEMU.

## Falsifiers

- The compiler emits a freestanding function for the documented signature.
  Extra statements, a mismatched signature and a hosted call produce source
  diagnostics and no IR.
- On Apple Virtualization and QEMU, the image compiled from the sample must
  produce an observed guest-initiated shutdown. An image compiled from a
  wrong-answer source with the same boot harness must reach the host deadline.
  An error, an early host stop or the VM start callback alone fails the check.
- Inspect the resulting ELF for the exported entry, AArch64 machine type and
  resolved symbols. Rerun the hosted native and frontend guards after any
  shared compiler change. Reverting this experimental commit restores the
  previous build surface.

## Observed evidence on 2026-11-28

- The pinned Crystal 1.21.1 build ran the probe on Apple Silicon with macOS
  26.7.3 and QEMU 11.1.3. The same positive image yielded delegate
  `guestDidStop` on Apple and QMP `guest=true, reason=guest-shutdown` on
  QEMU/TCG. Changing only `stored + 1` to `stored + 2` in the guest source
  produced a second linked image that reached the three-second host timeout
  on both runners. QEMU also reported a running VM at that deadline.
- An independent build of the sample also shut down under QEMU/HVF. A
  `challenge * 2147483647` control reached the host deadline under
  QEMU/HVF, QEMU/TCG and Apple Virtualization. ELF inspection found the
  exported `kernel_main` and no undefined symbols. Under QEMU/TCG, LLDB
  stopped at the Adamas function by name. It observed argument `13`,
  the sentinel at the supplied address, then value `40` and status `0`
  after the return. In the wrong-answer image, LLDB observed `41` in
  the slot and stepped into the failure wait loop.
- The pinned focused compiler, pointer-refusal, common-lib grammar and
  scalar-emission-plan specs passed 41 examples. The hosted native, function,
  freestanding and common-lib specs passed 95 examples in a disposable
  worktree after refreshing the manifest hash for the system `/usr/bin/ld`
  wrapper there. The clean parent commit reproduced the five host-manifest
  errors. The Command Line Tools linker's hash matched the manifest.

Rerun the two-image probe and the focused specs after changes to the entry
ABI, scalar emitter, guest harness, host SDK, LLVM or QEMU. The breakpoint
procedure covers function symbols. Source-line debugging needs DWARF
emission from the Adamas compiler.
