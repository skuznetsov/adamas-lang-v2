require "spec"
require "json"
require "digest/sha256"
require "file_utils"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/scheduler/elf_proof"

private def free_elf_tools(target : String) : Tuple(String, String, String, String)
  arch = target.starts_with?("x86_64") ? "x86_64" : "aarch64"
  manifest = JSON.parse(File.read(File.expand_path("../../tools/native/freestanding-#{arch}.json", __DIR__)))
  manifest["target"].as_s.should eq(target)
  manifest["profile"].as_s.should eq("freestanding-scheduler-no-alloc-v1")
  tools = manifest["tools"]
  %w(clang opt llc llvm_objdump).each do |name|
    tool = tools[name]
    actual = File.open(tool["path"].as_s) { |file| Digest::SHA256.hexdigest(file) }
    raise "#{name} differs from pinned freestanding toolchain" unless actual == tool["sha256"].as_s
  end
  {tools["clang"]["path"].as_s, tools["opt"]["path"].as_s,
   tools["llc"]["path"].as_s, tools["llvm_objdump"]["path"].as_s}
end

private def free_elf_fixture(directory : String, target : String, name : String, source : String,
                             tools : Tuple(String, String, String, String), stack_protector = false) : String
  clang, opt, llc, _ = tools
  c = File.join(directory, "#{name}.c")
  ir = File.join(directory, "#{name}.ll")
  bc = File.join(directory, "#{name}.bc")
  obj = File.join(directory, "#{name}.o")
  File.write(c, source)
  args = ["--no-default-config", "-target", target, "-ffreestanding", "-fno-builtin",
          "-fno-jump-tables", "-fno-ident", "-fno-unwind-tables",
          "-fno-asynchronous-unwind-tables", "-fPIC", "-Xclang", "-disable-O0-optnone",
          "-S", "-emit-llvm"]
  if stack_protector
    args << "-fstack-protector-all"
    args << "-mstack-protector-guard=global"
  else
    args << "-fno-stack-protector"
  end
  args.concat([c, "-o", ir])
  log = IO::Memory.new
  Process.run(clang, args, output: log, error: log).success?.should be_true, log.to_s
  log.clear
  Process.run(opt, ["-passes=default<O2>", ir, "-o", bc], output: log, error: log).success?.should be_true, log.to_s
  log.clear
  Process.run(llc, ["-relocation-model=pic", "-O2", "-filetype=obj", bc, "-o", obj],
    output: log, error: log).success?.should be_true, log.to_s
  obj
end

private def free_reject(path : String, target : String, objdump : String, label : String, expected : Regex) : Nil
  reason = AdamasV2::SchedulerElfProof.failure(path, "schedule", Set(String).new, target, objdump)
  raise "accepted freestanding #{label} for #{target}" unless reason
  reason.should match(expected), "#{label} on #{target} refused for the wrong reason: #{reason}"
end

private def free_reader(path : String, target : String, objdump : String)
  x86 = target.starts_with?("x86_64")
  reader = AdamasV2::SchedulerElfProof::Reader.new(File.read(path).to_slice, x86, true)
  reader.parse!
  reader.disassemble!(path, objdump)
  reader
end

private def free_put(bytes : Bytes, at : Int64, value : Int64, width : Int32) : Nil
  width.times { |n| bytes[at + n] = ((value >> (n * 8)) & 0xff).to_u8 }
end

private def free_branch_fixture_source : String
  <<-'C'
  #if defined(__x86_64__)
  __asm__(
    ".text\n"
    ".globl schedule\n"
    ".type schedule,@function\n"
    "schedule:\n"
    "test %rdi, %rdi\n"
    "je 1f\n"
    "lea 1(%rdi), %rax\n"
    "ret\n"
    "1:\n"
    "lea -1(%rdi), %rax\n"
    "ret\n"
    ".size schedule, .-schedule\n"
  );
  #else
  __asm__(
    ".text\n"
    ".globl schedule\n"
    ".type schedule,%function\n"
    "schedule:\n"
    "cbz x0, 1f\n"
    "add x0, x0, #1\n"
    "ret\n"
    "1:\n"
    "sub x0, x0, #1\n"
    "ret\n"
    ".size schedule, .-schedule\n"
  );
  #endif
  C
end

private def free_gap_fixture_source : String
  <<-'C'
  #if defined(__x86_64__)
  __asm__(".pushsection .text,\"ax\",@progbits\n.byte 0x0f, 0x0b\n.popsection\n");
  #else
  __asm__(".pushsection .text,\"ax\",%progbits\n.word 0xd4200000\n.popsection\n");
  #endif
  unsigned long schedule(unsigned long x) { return x + 1; }
  C
end

describe AdamasV2::SchedulerElfProof do
  it "accepts helper-free freestanding integer objects and rejects unsafe object features" do
    directory = File.tempname("scheduler-freestanding-elf-proof")
    Dir.mkdir(directory, 0o700)
    begin
      targets = %w(aarch64-unknown-none-elf x86_64-unknown-none-elf)
      targets.each do |target|
        tools = free_elf_tools(target)
        _, _, _, objdump = tools
        plain = free_elf_fixture(directory, target, "plain", <<-'C', tools)
          unsigned long schedule(unsigned long x, unsigned long y) {
            return (x + 3UL) * (y | 1UL);
          }
          C
        AdamasV2::SchedulerElfProof.failure(plain, "schedule", Set(String).new, target, objdump).should be_nil

        hosted = File.read(plain).to_slice.dup
        hosted[7] = 3_u8
        hosted_path = File.join(directory, "hosted.o")
        File.write(hosted_path, hosted)
        free_reject(hosted_path, target, objdump, "Linux OSABI", /expected ELF64/)
        AdamasV2::SchedulerElfProof.failure(plain, "schedule", Set{"ad_sys_read"}, target, objdump)
          .should eq("unknown kernel helper profile")

        local = free_elf_fixture(directory, target, "local", <<-'C', tools)
          static __attribute__((noinline)) unsigned long local_step(unsigned long x) {
            return x + 1;
          }
          unsigned long schedule(unsigned long x) { return local_step(x) + 2; }
          C
        AdamasV2::SchedulerElfProof.failure(local, "schedule", Set(String).new, target, objdump).should be_nil

        cases = {} of Tuple(String, Regex) => String
        cases[{"untrusted helper import", /unproved import foreign_step/}] = <<-'C'
          extern unsigned long foreign_step(unsigned long);
          unsigned long schedule(unsigned long x) { return foreign_step(x); }
          C
        cases[{"kernel helper import", /unproved import ad_sys_read/}] = <<-'C'
          extern long ad_sys_read(long);
          unsigned long schedule(unsigned long x) { return (unsigned long)ad_sys_read((long)x); }
          C
        cases[{"stack guard import", /stack protector import/}] = <<-'C'
          extern unsigned long __stack_chk_guard;
          unsigned long schedule(unsigned long x) { return x ^ __stack_chk_guard; }
          C
        cases[{"stack failure import", /unproved import __stack_chk_fail/}] = <<-'C'
          extern void __stack_chk_fail(void) __attribute__((noreturn));
          unsigned long schedule(unsigned long x) {
            if (x == 0) __stack_chk_fail();
            return x;
          }
          C
        cases[{"memset and memcpy imports", /unproved import mem(set|cpy)/}] = <<-'C'
          extern void *memset(void *, int, unsigned long);
          extern void *memcpy(void *, const void *, unsigned long);
          unsigned long schedule(unsigned char *destination, const unsigned char *source, unsigned long x) {
            memset(destination, (int)x, 8);
            memcpy(destination, source, 8);
            return destination[0];
          }
          C
        cases[{"system call", /unexpected (syscall|svc)/}] = <<-'C'
          unsigned long schedule(unsigned long x) {
          #if defined(__x86_64__)
            __asm__ volatile("syscall");
          #else
            __asm__ volatile("svc #0");
          #endif
            return x;
          }
          C
        cases[{"floating point", /floating-point or SIMD/}] = <<-'C'
          double schedule(double x, double y) { return x + y; }
          C
        cases[{"SIMD using a shared data mnemonic", /floating-point or SIMD/}] = <<-'C'
          typedef float vector4 __attribute__((vector_size(16)));
          vector4 schedule(const vector4 *value) { return *value; }
          C
        cases[{"thread-local state", /TLS or segment access|unexpected machine transition mrs/}] = <<-'C'
          unsigned long schedule(void) {
            unsigned long value;
          #if defined(__x86_64__)
            __asm__ volatile("movq %%fs:0x28, %0" : "=r"(value));
          #else
            __asm__ volatile("mrs %0, tpidr_el0" : "=r"(value));
          #endif
            return value;
          }
          C
        cases[{"indirect call", /indirect/}] = <<-'C'
          typedef unsigned long (*step_fn)(unsigned long);
          unsigned long schedule(step_fn step, unsigned long x) { return step(x); }
          C

        if target.starts_with?("x86_64")
          cases[{"red-zone memory below rsp", /visible red-zone access/}] = <<-'C'
            unsigned long schedule(unsigned long x) {
              __asm__ volatile("movq %0, -8(%%rsp)" : : "r"(x) : "memory");
              return x;
            }
            C
        end

        cases.each do |(label, expected), source|
          path = free_elf_fixture(directory, target, label.gsub(/[^a-z]+/i, "-"), source, tools)
          free_reject(path, target, objdump, label, expected)
        end

        canary = free_elf_fixture(directory, target, "canary", <<-'C', tools, true)
          unsigned long schedule(unsigned long x) {
            volatile unsigned char local[16];
            local[0] = (unsigned char)x;
            return local[0];
          }
          C
        free_reject(canary, target, objdump, "stack canary and runtime handler", /stack protector import|unproved import __stack_chk_fail/)

        branch = free_elf_fixture(directory, target, "branch", free_branch_fixture_source, tools)
        AdamasV2::SchedulerElfProof.failure(branch, "schedule", Set(String).new, target, objdump).should be_nil
        reader = free_reader(branch, target, objdump)
        function = reader.functions.values.find { |f| f.name == "schedule" }.not_nil!
        conditional = reader.instructions.values.find do |i|
          i.section == function.section && i.offset >= function.value && i.offset < function.value + function.size &&
            (target.starts_with?("x86_64") ? {"je", "jne"}.includes?(i.op) : {"cbz", "cbnz"}.includes?(i.op))
        end.not_nil!
        bytes = File.read(branch).to_slice.dup
        at = reader.sections[conditional.section].offset + conditional.offset
        if target.starts_with?("x86_64")
          if conditional.size == 2
            bytes[at + 1] = 0x7f_u8
          else
            free_put(bytes, at + 2, 0x100_i64, 4)
          end
        else
          word = reader.word(conditional.section, conditional.offset)
          free_put(bytes, at, (word & ~(0x7ffff_i64 << 5)) | (0x40_i64 << 5), 4)
        end
        mutant = File.join(directory, "bad-branch-#{target}.o")
        File.write(mutant, bytes)
        free_reject(mutant, target, objdump, "branch outside the function", /branch into/)

        gap = free_elf_fixture(directory, target, "gap", free_gap_fixture_source, tools)
        free_reject(gap, target, objdump, "unowned executable text gap", /unexpected executable padding|invalid instruction/)
      end
    ensure
      FileUtils.rm_rf(directory)
    end
  end
end
