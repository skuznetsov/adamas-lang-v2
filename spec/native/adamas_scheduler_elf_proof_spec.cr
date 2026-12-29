require "spec"
require "json"
require "digest/sha256"
require "file_utils"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/scheduler/elf_proof"

private def elf_tools(target : String) : Tuple(String, String, String, String)
  arch = target.starts_with?("x86_64") ? "x86_64" : "aarch64"
  path = File.expand_path("../../tools/native/linux-#{arch}.json", __DIR__)
  manifest = JSON.parse(File.read(path))
  raise "wrong Linux toolchain target" unless manifest["target"].as_s == target
  tools = manifest["tools"]
  %w(clang opt llc llvm_objdump).each do |name|
    tool = tools[name]
    actual = File.open(tool["path"].as_s) { |file| Digest::SHA256.hexdigest(file) }
    raise "#{name} differs from pinned Linux toolchain" unless actual == tool["sha256"].as_s
  end
  clang = tools["clang"]["path"].as_s
  {clang, tools["opt"]["path"].as_s, tools["llc"]["path"].as_s,
   tools["llvm_objdump"]["path"].as_s}
end

private def elf_fixture(directory : String, target : String, source : String) : String
  clang, opt, llc, _ = elf_tools(target)
  c = File.join(directory, "probe.c")
  ir = File.join(directory, "probe.ll")
  bc = File.join(directory, "probe.bc")
  obj = File.join(directory, "probe.o")
  File.write(c, source)
  log = IO::Memory.new
  args = ["-target", target, "-ffreestanding", "-fno-builtin", "-fno-jump-tables",
          "-fstack-protector-all", "-fPIC", "-fno-unwind-tables",
          "-fno-asynchronous-unwind-tables", "-fno-ident", "-Xclang",
          "-disable-O0-optnone", "-S", "-emit-llvm", c, "-o", ir]
  args.unshift("-mstack-protector-guard=global") if target.starts_with?("aarch64")
  Process.run(clang, args, output: log, error: log).success?.should be_true, log.to_s
  File.open(ir, "a") { |f| f << AdamasV2::SchedulerKernel::STACK_FAILURE }
  Process.run(opt, ["-passes=default<O2>", ir, "-o", bc], output: log, error: log).success?.should be_true, log.to_s
  Process.run(llc, ["-relocation-model=pic", "-O2", "-disable-machine-cse",
                    "-enable-misched=false", "-enable-post-misched=false",
                    "-disable-post-ra", "-filetype=obj", bc, "-o", obj],
    output: log, error: log).success?.should be_true, log.to_s
  obj
end

private def elf_put(bytes : Bytes, at : Int64, value : Int64, width : Int32) : Nil
  width.times { |n| bytes[at + n] = ((value >> (n * 8)) & 0xff).to_u8 }
end

private def elf_instructions(reader : AdamasV2::SchedulerElfProof::Reader, name : String)
  f = reader.functions.values.find { |s| s.name == name }.not_nil!
  reader.instructions.values.select { |i| i.section == f.section &&
    i.offset >= f.value && i.offset < f.value + f.size }.sort_by(&.offset)
end

private def elf_reject(path : String, target : String, helpers : Set(String), objdump : String,
                       label : String, & : Bytes ->) : Nil
  bytes = File.read(path).to_slice.dup
  yield bytes
  mutant = File.join(File.dirname(path), "mutant.o")
  File.write(mutant, bytes)
  reason = AdamasV2::SchedulerElfProof.failure(mutant, "schedule", helpers, target, objdump)
  raise "accepted #{label} for #{target}" unless reason
  expected = case label
             when "wrong machine"                    then "expected ELF64"
             when "kernel selector"                  then "invalid kernel selector"
             when "poll argument"                    then "invalid poll arguments"
             when "flags argument"                   then "invalid flags arguments"
             when "clock argument"                   then "invalid clock arguments"
             when "epoll create arguments"           then "invalid epoll create arguments"
             when "epoll wait arguments"             then "invalid epoll wait arguments"
             when "call relocation"                  then "invalid code relocation"
             when "stack guard load"                 then target.starts_with?("x86_64") ? "special register" : "stack guard page"
             when "stack failure instruction"        then "invalid local stack handler"
             when "flipped stack check"              then "stack check does not call"
             when "branch into kernel template"      then "branch into kernel template"
             when "branch into stack check"          then "branch into stack check"
             when "branch into stack store"          then "branch into stack check"
             when "branch into check branch"         then "branch into stack check"
             when "branch into instruction interior" then "instruction interior"
             when "indirect call"                    then "indirect or unsupported branch"
             when "indirect arm call"                then "indirect branch or return"
             when "unclassified instruction"         then "unsupported #{target.starts_with?("x86") ? "x86" : "AArch64"} instruction"
             else                                         raise "unknown mutation"
             end
  raise "#{label} for #{target} failed for an unexpected reason #{reason}" unless reason.includes?(expected)
end

private def elf_branch(bytes : Bytes, at : Int64, from : Int64, dest : Int64, x86 : Bool) : Nil
  if x86
    bytes[at] = 0xe9_u8
    elf_put(bytes, at + 1, dest - from - 5, 4)
  else
    delta = dest - from
    raise "unaligned branch" unless delta % 4 == 0
    elf_put(bytes, at, 0x14000000_i64 | ((delta // 4) & 0x03ffffff), 4)
  end
end

private def elf_kernel_source : String
  <<-'C'
  typedef unsigned long size_t;
  typedef unsigned int uint32_t;
  typedef unsigned long uint64_t;
  typedef long ssize_t;
  typedef unsigned long nfds_t;
  struct pollfd { int fd; short events, revents; };
  struct timespec { long tv_sec, tv_nsec; };
  #define NULL ((void *)0)
  #define F_GETFL 3
  #define CLOCK_BOOTTIME 7
  #define AD_HAS_IO 1
  #define AD_HAS_TIMER 1
  #define AD_HAS_READ 1
  #define AD_HAS_WRITE 1
  #define AD_HAS_WATCHES 1
  C
end

private def elf_source : String
  elf_kernel_source + "\n" +
    {{ read_file("#{__DIR__}/../../src/adamas_v2/native/scheduler/linux_kernel.h") }} + <<-'C'

  long schedule(long x) {
    return ad_sys_read(1, (void *)x, 2) + ad_sys_write(1, (void *)x, 2) +
      ad_sys_close(1) + ad_sys_flags(1) + ad_sys_poll((void *)x, 1, (void *)x) +
      ad_sys_clock((void *)x) + ad_sys_epoll_create() +
      ad_sys_epoll_ctl(1, 2, 3, (struct ad_ep_event *)x) +
      ad_sys_epoll_wait(1, (struct ad_ep_event *)x, 4, 5);
  }
  C
end

describe AdamasV2::SchedulerElfProof do
  it "checks the two Linux ABIs and rejects altered instructions, edges, and imports" do
    directory = File.tempname("scheduler-elf-proof")
    Dir.mkdir(directory, 0o700)
    begin
      helpers = %w(ad_sys_read ad_sys_write ad_sys_close ad_sys_flags ad_sys_poll ad_sys_clock
        ad_sys_epoll_create ad_sys_epoll_ctl ad_sys_epoll_wait).to_set
      %w(x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu).each do |target|
        _, _, _, objdump = elf_tools(target)
        source = elf_source
        path = elf_fixture(directory, target, source)
        AdamasV2::SchedulerElfProof.failure(path, "schedule", helpers, target, objdump).should be_nil
        x86 = target.starts_with?("x86_64")
        reader = AdamasV2::SchedulerElfProof::Reader.new(File.read(path).to_slice, x86)
        reader.parse!
        reader.disassemble!(path, objdump)
        base = ->(section : Int32, offset : Int64) { reader.sections[section].offset + offset }
        poll = elf_instructions(reader, "ad_sys_poll")
        trap = poll.index { |i| i.op == (x86 ? "syscall" : "svc") }.not_nil!
        poll_site = poll[trap]
        handler = elf_instructions(reader, "__stack_chk_fail").first
        schedule = elf_instructions(reader, "schedule")
        call = schedule.find { |i| i.op == (x86 ? "callq" : "bl") }.not_nil!
        raise "fixture call has a relocation" if reader.relocs.has_key?({call.section, call.offset + (x86 ? 1 : 0)})
        comparison = schedule.reverse.find { |i| i.op == (x86 ? "cmpq" : "cmp") }.not_nil!
        branch = schedule.reverse.find { |i| {"jne", "je", "b.ne", "b.eq"}.includes?(i.op) }.not_nil!
        first_guard = schedule.index do |i|
          x86 ? i.args.includes?("%fs:0x28") : reader.relocs[{i.section, i.offset}]?.try(&.kind) == 311
        end.not_nil!
        guard_store = schedule[first_guard + (x86 ? 1 : 3)]
        guard = poll.find { |i| x86 ? i.args.includes?("%fs:0x28") : reader.relocs[{i.section, i.offset}]?.try(&.kind) == 311 }.not_nil!
        selector = poll[trap - 1]
        fixed = poll[trap - 2]
        elf_reject(path, target, helpers, objdump, "unclassified instruction") do |bytes|
          at = base.call(call.section, call.offset)
          if x86
            # A far return cannot be treated as an ordinary data instruction.
            elf_put(bytes, at, 0x90909090cb_i64, 5)
          else
            elf_put(bytes, at, 0xd503209f_i64, 4) # SEV
          end
        end
        elf_reject(path, target, helpers, objdump, "wrong machine") do |bytes|
          elf_put(bytes, 18_i64, x86 ? 183_i64 : 62_i64, 2)
        end
        elf_reject(path, target, helpers, objdump, "kernel selector") do |bytes|
          at = base.call(selector.section, selector.offset)
          if x86
            bytes[at + 1] ^= 1_u8
          else
            elf_put(bytes, at, reader.word(selector.section, selector.offset) ^ 0x20, 4)
          end
        end
        elf_reject(path, target, helpers, objdump, "poll argument") do |bytes|
          at = base.call(fixed.section, fixed.offset)
          if x86
            bytes[at + 2] ^= 1_u8
          else
            elf_put(bytes, at, reader.word(fixed.section, fixed.offset) ^ 0x20, 4)
          end
        end
        {"ad_sys_flags" => "flags argument", "ad_sys_clock" => "clock argument"}.each do |name, label|
          body = elf_instructions(reader, name)
          n = body.index { |i| i.op == (x86 ? "syscall" : "svc") }.not_nil!
          arg = body[n - (name == "ad_sys_flags" ? 3 : 2)]
          elf_reject(path, target, helpers, objdump, label) do |bytes|
            at = base.call(arg.section, arg.offset)
            if x86
              bytes[at + 1] ^= 1_u8
            else
              elf_put(bytes, at, reader.word(arg.section, arg.offset) ^ 0x20, 4)
            end
          end
        end
        %w(ad_sys_epoll_create ad_sys_epoll_ctl ad_sys_epoll_wait).each do |name|
          body = elf_instructions(reader, name)
          n = body.index { |i| i.op == (x86 ? "syscall" : "svc") }.not_nil!
          selector_insn = body[n - 1]
          elf_reject(path, target, helpers, objdump, "kernel selector") do |bytes|
            at = base.call(selector_insn.section, selector_insn.offset)
            if x86
              bytes[at + 1] ^= 1_u8
            else
              elf_put(bytes, at, reader.word(selector_insn.section, selector_insn.offset) ^ 0x20, 4)
            end
          end
        end
        {
          {"ad_sys_epoll_create", "epoll create arguments", 2},
          {"ad_sys_epoll_wait", "epoll wait arguments", 3}, # null signal mask
          {"ad_sys_epoll_wait", "epoll wait arguments", 2}, # signal mask size
        }.each do |name, label, distance|
          body = elf_instructions(reader, name)
          n = body.index { |i| i.op == (x86 ? "syscall" : "svc") }.not_nil!
          argument = body[n - distance]
          elf_reject(path, target, helpers, objdump, label) do |bytes|
            at = base.call(argument.section, argument.offset)
            if x86
              bytes[at + 1] ^= 1_u8
            else
              elf_put(bytes, at, reader.word(argument.section, argument.offset) ^ 0x20, 4)
            end
          end
        end
        relocation = reader.relocs.values.find do |r|
          sym = reader.symbols[r.symbol]
          {4_i64, 283_i64}.includes?(r.kind) && sym.section == handler.section &&
            sym.value + r.addend + (x86 ? 4 : 0) == handler.offset
        end.not_nil!
        rela = reader.sections.find { |s| s.kind == 4 && s.info == relocation.section }.not_nil!
        record = (0_i64...(rela.size // 24)).map { |n| rela.offset + n * 24 }.find do |at|
          reader.signed64(at) == relocation.offset
        end.not_nil!
        elf_reject(path, target, helpers, objdump, "call relocation") do |bytes|
          elf_put(bytes, record + 8, relocation.kind, 8)
        end
        elf_reject(path, target, helpers, objdump, "stack guard load") do |bytes|
          at = base.call(guard.section, guard.offset)
          if x86
            bytes[at + 5] = 0x20_u8
          else
            elf_put(bytes, at, reader.word(guard.section, guard.offset) | 0x20, 4)
          end
        end
        elf_reject(path, target, helpers, objdump, "stack failure instruction") do |bytes|
          at = base.call(handler.section, handler.offset)
          elf_put(bytes, at, x86 ? 0x90c3_i64 : 0xd503201f_i64, x86 ? 2 : 4)
        end
        elf_reject(path, target, helpers, objdump, "flipped stack check") do |bytes|
          at = base.call(branch.section, branch.offset)
          if x86
            if branch.size == 2
              bytes[at] ^= 1_u8
            else
              bytes[at + 1] ^= 1_u8
            end
          else
            elf_put(bytes, at, reader.word(branch.section, branch.offset) ^ 1, 4)
          end
        end
        elf_reject(path, target, helpers, objdump, "branch into kernel template") do |bytes|
          elf_branch(bytes, base.call(call.section, call.offset), call.offset, poll_site.offset, x86)
        end
        elf_reject(path, target, helpers, objdump, "branch into stack check") do |bytes|
          elf_branch(bytes, base.call(call.section, call.offset), call.offset, comparison.offset, x86)
        end
        elf_reject(path, target, helpers, objdump, "branch into stack store") do |bytes|
          elf_branch(bytes, base.call(call.section, call.offset), call.offset, guard_store.offset, x86)
        end
        elf_reject(path, target, helpers, objdump, "branch into check branch") do |bytes|
          elf_branch(bytes, base.call(call.section, call.offset), call.offset, branch.offset, x86)
        end
        if x86
          elf_reject(path, target, helpers, objdump, "branch into instruction interior") do |bytes|
            elf_branch(bytes, base.call(call.section, call.offset), call.offset, comparison.offset + 1, true)
          end
          elf_reject(path, target, helpers, objdump, "indirect call") do |bytes|
            elf_put(bytes, base.call(call.section, call.offset), 0x9090d0ff_i64, 4)
            bytes[base.call(call.section, call.offset) + 4] = 0x90_u8
          end
        else
          elf_reject(path, target, helpers, objdump, "indirect arm call") do |bytes|
            elf_put(bytes, base.call(call.section, call.offset), 0xd63f0000_i64, 4)
          end
        end
        foreign = source.sub("long schedule(long x)", "extern long foreign(long);\nlong schedule(long x)")
          .sub("return ad_sys_read", "return foreign(x) + ad_sys_read")
        foreign_path = elf_fixture(directory, target, foreign)
        reason = AdamasV2::SchedulerElfProof.failure(foreign_path, "schedule", helpers, target, objdump)
        raise "foreign call was not rejected as an import" unless reason.try(&.includes?("unproved import foreign"))
      end
    ensure
      FileUtils.rm_rf(directory)
    end
  end
end
