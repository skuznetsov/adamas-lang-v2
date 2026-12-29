require "spec"
require "json"
require "file_utils"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/scheduler/object_proof"
require "../support/toolchain_manifest"

private def scheduler_object(directory : String, source : String, common : Bool = false, *, protect_all : Bool = false, local_failure : Bool = false) : Bytes
  manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
  clang = manifest["tools"]["clang"]["path"].as_s
  path = File.join(directory, "probe.c")
  object = File.join(directory, "probe.o")
  File.write(path, source)
  args = ["-target", manifest["target"].as_s, "-O1", "-fno-builtin",
          protect_all ? "-fstack-protector-all" : "-fstack-protector-strong", "-fno-jump-tables", common ? "-fcommon" : "-fno-common"]
  log = IO::Memory.new
  if protect_all || local_failure
    # Match the production pipeline's private terminal handler. The backend
    # inserts stack-protector calls after LLVM IR optimization.
    ir = File.join(directory, "probe.ll")
    args.concat(["-S", "-emit-llvm", path, "-o", ir])
    Process.run(clang, args, output: log, error: log).success?.should be_true, log.to_s
    File.open(ir, "a") { |f| f << AdamasV2::SchedulerKernel::STACK_FAILURE }
    llc = manifest["tools"]["llc"]["path"].as_s
    Process.run(llc, ["-filetype=obj", ir, "-o", object], output: log, error: log).success?.should be_true, log.to_s
  else
    args.concat(["-c", path, "-o", object])
    Process.run(clang, args, output: log, error: log).success?.should be_true, log.to_s
  end
  File.read(object).to_slice
end

private def scheduler_text_header(bytes : Bytes) : Int32
  (0..(bytes.size - 80)).find do |i|
    bytes[i, 7] == "__text\0".to_slice && bytes[i + 16, 7] == "__TEXT\0".to_slice
  end.not_nil!
end

private def scheduler_word(bytes : Bytes, pos : Int32) : UInt32
  IO::ByteFormat::LittleEndian.decode(UInt32, bytes[pos, 4])
end

private def scheduler_symbol(bytes : Bytes, wanted : String) : Tuple(Int32, Int32)
  command = 32
  while scheduler_word(bytes, command) != 2
    command += scheduler_word(bytes, command + 4).to_i
  end
  symoff = scheduler_word(bytes, command + 8).to_i
  count = scheduler_word(bytes, command + 12).to_i
  stroff = scheduler_word(bytes, command + 16).to_i
  count.times do |index|
    pos = symoff + index * 16
    start = stroff + scheduler_word(bytes, pos).to_i
    finish = start
    while bytes[finish] != 0
      finish += 1
    end
    if String.new(bytes[start, finish - start]) == wanted
      return {index, scheduler_word(bytes, pos + 8).to_i}
    end
  end
  raise "missing symbol #{wanted}"
end

private def scheduler_kernel_source : String
  selectors = {
    "ad_sys_read"     => 396,
    "ad_sys_write"    => 397,
    "ad_sys_close"    => 399,
    "ad_sys_flags"    => 406,
    "ad_sys_poll"     => 417,
    "ad_sys_kqueue"   => 362,
    "ad_sys_kevent64" => 369,
    "ad_sys_ticks"    => -4,
    "ad_sys_timebase" => -89,
  }
  String.build do |source|
    source << "#include <stdint.h>\n"
    selectors.each do |name, selector|
      if name == "ad_sys_kqueue"
        source << "static __attribute__((noinline)) long ad_sys_kqueue(void) { "
        source << "register long result __asm__(\"x0\"); "
        source << "__asm__ volatile(\"mov x16, ##{selector}\\n\\tsvc #0x80\\n\\tcneg x0, x0, cs\" "
        source << ": \"=r\"(result) : : \"x16\", \"x17\", \"cc\", \"memory\"); return result; }\n"
      elsif name == "ad_sys_kevent64"
        source << "static __attribute__((noinline)) long ad_sys_kevent64(long kq, void *changes, long nc, void *events, long ne, uint32_t flags, void *timeout) { "
        source << "register long x0 __asm__(\"x0\") = kq; "
        source << "register long x1 __asm__(\"x1\") = (long)changes; "
        source << "register long x2 __asm__(\"x2\") = nc; "
        source << "register long x3 __asm__(\"x3\") = (long)events; "
        source << "register long x4 __asm__(\"x4\") = ne; "
        source << "register long x5 __asm__(\"x5\") = (long)flags; "
        source << "register long x6 __asm__(\"x6\") = (long)timeout; "
        source << "__asm__ volatile(\"mov x16, ##{selector}\\n\\tsvc #0x80\\n\\tcneg x0, x0, cs\" "
        source << ": \"+r\"(x0), \"+r\"(x1), \"+r\"(x2), \"+r\"(x3), \"+r\"(x4), \"+r\"(x5), \"+r\"(x6) : : \"x16\", \"x17\", \"cc\", \"memory\"); return x0; }\n"
      else
        prefix = name == "ad_sys_flags" ? "mov x1, #3\\n\\tmov x2, #0\\n\\t" : ""
        suffix = selector >= 0 ? "\\n\\tcneg x0, x0, cs" : ""
        clobbers = name == "ad_sys_flags" ? "\"x1\", \"x2\", " : ""
        source << "static __attribute__((noinline)) long #{name}(long x) { "
        source << "register long result __asm__(\"x0\") = x; "
        source << "__asm__ volatile(\"#{prefix}mov x16, ##{selector}\\n\\tsvc #0x80#{suffix}\" "
        source << ": \"+r\"(result) : : #{clobbers}\"x16\", \"cc\", \"memory\"); return result; }\n"
      end
    end
    source << "long schedule(long x) { return "
    source << selectors.keys.map do |name|
      case name
      when "ad_sys_kqueue"
        "#{name}()"
      when "ad_sys_kevent64"
        "#{name}(x, (void *)x, x, (void *)x, x, (uint32_t)x, (void *)x)"
      else
        "#{name}(x)"
      end
    end.join(" + ")
    source << "; }\n"
  end
end

describe AdamasV2::SchedulerObjectProof do
  it "checks each named kernel template, private handler and branch target" do
    directory = File.tempname("scheduler-kernel-proof")
    Dir.mkdir(directory, 0o700)
    begin
      proof = AdamasV2::SchedulerObjectProof
      profile = AdamasV2::SchedulerKernel::SELECTORS.keys.to_set
      bytes = scheduler_object(directory, scheduler_kernel_source, protect_all: true)
      proof.failure(bytes, "schedule", profile).should be_nil
      proof.failure(bytes, "schedule", Set(String).new).should_not be_nil
      proof.failure(bytes, "schedule", profile | %w(_close).to_set).should eq("unknown kernel helper profile")

      text = scheduler_text_header(bytes)
      offset = scheduler_word(bytes, text + 48).to_i
      address = scheduler_word(bytes, text + 32).to_i
      reloc = scheduler_word(bytes, text + 56).to_i
      count = scheduler_word(bytes, text + 60).to_i
      records = Array.new(count) { |i| reloc + i * 8 }
      starts = profile.map { |name| {name, scheduler_symbol(bytes, "_#{name}")[1]} }.to_h
      handler = scheduler_symbol(bytes, "___stack_chk_fail")[1]
      starts.each do |name, start|
        finish = (starts.values + [handler]).select { |p| p > start }.min? || (address + scheduler_word(bytes, text + 40).to_i)
        site = (start...finish).step(4).find { |p| scheduler_word(bytes, offset + p - address) == 0xd4001001_u32 }.not_nil!
        pos = offset + site - address
        # Missing or duplicate SVC, wrong selector, and the wrong return
        # convention must all fail for each emitted helper.
        mutations = [
          {pos, 0xd503201f_u32},
          {offset + start - address, 0xd4001001_u32},
          {pos - 4, 0xd2800010_u32},
          {pos + 4, name.starts_with?("ad_sys_t") ? 0xda803400_u32 : 0xd503201f_u32},
        ]
        if name == "ad_sys_kevent64"
          selector = AdamasV2::SchedulerKernel::SELECTORS[name].to_u32
          # The selector must remain in x16 and match the pinned syscall.
          mutations << {pos - 4, 0xd2800010_u32 | (363_u32 << 5)}
          mutations << {pos - 4, 0xd2800010_u32 | ((selector + 1) << 5)}
          mutations << {pos - 4, scheduler_word(bytes, pos - 4) ^ 1_u32}
          mutations << {pos, 0xd4001021_u32}
          mutations << {pos + 4, 0xda803401_u32}
        end
        if name == "ad_sys_flags"
          mutations << {pos - 12, 0xd2800081_u32}
          mutations << {pos - 8, 0xd2800022_u32}
        end
        mutations.each do |(where, value)|
          damaged = bytes.dup
          IO::ByteFormat::LittleEndian.encode(value, damaged[where, 4])
          proof.failure(damaged, "schedule", profile).should_not be_nil, "#{name} at #{where}"
        end
      end

      damaged = bytes.dup
      IO::ByteFormat::LittleEndian.encode(0xd4200000_u32, damaged[offset + handler - address, 4])
      proof.failure(damaged, "schedule", profile).should eq("invalid local stack handler")

      name = "ad_sys_read"
      start = starts[name]
      site = (start...starts.values.select { |p| p > start }.min.not_nil!).step(4)
        .find { |p| scheduler_word(bytes, offset + p - address) == 0xd4001001_u32 }.not_nil!
      schedule = scheduler_symbol(bytes, "_schedule")[1]
      # All direct branch forms must reject entry to the selector or SVC.
      [site - 4, site, site + 4].each do |target|
        delta = (target - schedule) // 4
        [
          0x14000000_u32 | (delta & 0x03ffffff).to_u32,
          0x54000000_u32 | ((delta & 0x7ffff).to_u32 << 5),
          0x34000000_u32 | ((delta & 0x7ffff).to_u32 << 5),
          0x36000000_u32 | ((delta & 0x3fff).to_u32 << 5),
        ].each do |branch|
          damaged = bytes.dup
          IO::ByteFormat::LittleEndian.encode(branch, damaged[offset + schedule - address, 4])
          proof.failure(damaged, "schedule", profile).should eq("branch into kernel template")
        end
      end

      # A BR26 relocation to the correct symbol with a nonzero addend
      # must not bypass the same interior check.
      symbol = scheduler_symbol(bytes, "_#{name}")[0]
      call = records.find { |r| scheduler_word(bytes, r + 4) >> 28 == 2 &&
        (scheduler_word(bytes, r + 4) & 0xffffff) == symbol }.not_nil!
      call_offset = offset + scheduler_word(bytes, call).to_i
      damaged = bytes.dup
      IO::ByteFormat::LittleEndian.encode(0x94000000_u32 | ((site - start) // 4).to_u32, damaged[call_offset, 4])
      proof.failure(damaged, "schedule", profile).should eq("branch into kernel template")

      handler_symbol = scheduler_symbol(bytes, "___stack_chk_fail")[0]
      failure = records.find { |r| scheduler_word(bytes, r + 4) >> 28 == 2 &&
        (scheduler_word(bytes, r + 4) & 0xffffff) == handler_symbol }.not_nil!
      failure_offset = offset + scheduler_word(bytes, failure).to_i
      [0x14000000_u32, 0x94000001_u32].each do |branch|
        damaged = bytes.dup
        IO::ByteFormat::LittleEndian.encode(branch, damaged[failure_offset, 4])
        proof.failure(damaged, "schedule", profile).should eq("invalid stack handler branch")
      end
      # The same SVC is forbidden in an ordinary protected function.
      damaged = bytes.dup
      IO::ByteFormat::LittleEndian.encode(0xd4001001_u32, damaged[offset + schedule - address, 4])
      proof.failure(damaged, "schedule", profile).should eq("exception instruction in text")
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  it "requires protection and rejects weak, writable and misdirected guard or handler references" do
    directory = File.tempname("scheduler-guard")
    Dir.mkdir(directory, 0o700)
    begin
      proof = AdamasV2::SchedulerObjectProof
      closed = Set(String).new
      allowed = %w(_close).to_set
      leaf = scheduler_object(directory, "int schedule(int x) { return x; }", local_failure: true)
      proof.failure(leaf, "schedule", closed).should eq("missing stack protector")
      guarded = scheduler_object(directory, "int schedule(int x) { return x; }", protect_all: true)
      proof.failure(guarded, "schedule", closed).should be_nil
      source = "extern int close(int); int schedule(int x) { return close(x) + 1; }"
      host = scheduler_object(directory, source, protect_all: true)
      proof.failure(host, "schedule", allowed).should_not be_nil
      proof.failure(host, "schedule", closed).should eq("unproved import _close")
      heap = scheduler_object(directory, "extern void *malloc(unsigned long); void *schedule(void) { return malloc(4); }", protect_all: true)
      proof.failure(heap, "schedule", closed).should eq("unproved import _malloc")
      partial = scheduler_object(directory, "static __attribute__((noinline)) int helper(int x) { volatile char a[8]; a[0]=x; return a[0]; } int schedule(int x) { return helper(x) + 1; }", local_failure: true)
      proof.failure(partial, "schedule", closed).should eq("missing stack protector")

      bytes = guarded
      little = IO::ByteFormat::LittleEndian
      word = ->(pos : Int32) { little.decode(UInt32, bytes[pos, 4]) }
      text = scheduler_text_header(bytes)
      offset = word.call(text + 48).to_i
      reloc = word.call(text + 56).to_i
      count = word.call(text + 60).to_i
      records = Array.new(count) { |i| reloc + i * 8 }
      load = records.find { |r| word.call(r + 4) >> 28 == 6 }.not_nil!
      branch = records.find { |r| word.call(r + 4) >> 28 == 2 }.not_nil!
      guard = word.call(load + 4) & 0xffffff
      code = offset + word.call(load).to_i
      # Turn the GOT load into a store, use a different base, change the
      # following dereference, or add a displacement to the handler call.
      {
        {code, word.call(code) ^ 0x00400000_u32},
        {code, word.call(code) ^ 0x20_u32},
        {code + 4, 0xd503201f_u32},
        {offset + word.call(branch).to_i, 0x94000001_u32},
        {branch + 4, (word.call(branch + 4) & 0xff000000_u32) | guard},
        {load + 4, (word.call(load + 4) & 0xff000000_u32) | (word.call(branch + 4) & 0xffffff)},
      }.each do |(pos, value)|
        damaged = bytes.dup
        little.encode(value, damaged[pos, 4])
        proof.failure(damaged, "schedule", closed).should_not be_nil
      end
      command = 32
      while word.call(command) != 2 # LC_SYMTAB
        command += word.call(command + 4).to_i
      end
      symbol = word.call(command + 8).to_i + guard.to_i * 16
      {6, 8}.each do |field|
        damaged = bytes.dup
        damaged[symbol + field] = 0x40_u8 # weak reference or common size
        proof.failure(damaged, "schedule", closed).should eq("invalid imported symbol")
      end
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  it "accepts a self-contained entry and rejects imported, common, indirect and extra exported code" do
    directory = File.tempname("scheduler-proof")
    Dir.mkdir(directory, 0o700)
    begin
      good = scheduler_object(directory, "static __attribute__((noinline)) int helper(int x) { return x * 3; } int schedule(int x) { return helper(x) + 1; }")
      AdamasV2::SchedulerObjectProof.failure(good, "schedule").should be_nil
      AdamasV2::SchedulerObjectProof.failure(good, "different").should_not be_nil
      named = scheduler_object(directory, "int allocation_free(int x) { return x; }")
      AdamasV2::SchedulerObjectProof.failure(named, "allocation_free").should be_nil
      aligned = scheduler_object(directory, "int schedule(int i) { _Alignas(64) static const int a[] = {3, 2, 1, 0}; return a[i & 3]; }")
      AdamasV2::SchedulerObjectProof.failure(aligned, "schedule").should be_nil
      [
        {"int schedule(int x) { if (x) __builtin_trap(); return x; }", false},
        {"extern int hidden(int); int schedule(int x) { return hidden(x); }", false},
        {"int common; int schedule(int x) { return common + x; }", true},
        {"int schedule(int (*p)(int), int x) { return p(x) + 1; }", false},
        {"int other(int x) { return x; } int schedule(int x) { return other(x); }", false},
        {"static __attribute__((used,noinline)) int malloc(int x) { return x; } int schedule(int x) { return x; }", false},
        {"static volatile int state; __attribute__((constructor)) static void init(void) { state = 1; } int schedule(int x) { return x; }", false},
      ].each do |(source, common)|
        object = scheduler_object(directory, source, common)
        AdamasV2::SchedulerObjectProof.failure(object, "schedule").should_not be_nil, source
      end
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  it "checks branch targets and link-time fixups in executable text" do
    directory = File.tempname("scheduler-proof")
    Dir.mkdir(directory, 0o700)
    begin
      object = scheduler_object(directory, "int schedule(int i) { static const int a[] = {17, 21, 9, 13}; return a[i & 3]; }")
      AdamasV2::SchedulerObjectProof.failure(object, "schedule").should be_nil
      # Use the actual text section from clang, including its page fixups.
      little = IO::ByteFormat::LittleEndian
      text = scheduler_text_header(object)
      offset = little.decode(UInt32, object[text + 48, 4]).to_i
      reloc = little.decode(UInt32, object[text + 56, 4]).to_i
      count = little.decode(UInt32, object[text + 60, 4]).to_i
      count.should be >= 2
      fixup = little.decode(UInt32, object[reloc, 4]).to_i
      altered = object.dup
      little.encode(0x14000000_u32, altered[offset + fixup, 4])
      AdamasV2::SchedulerObjectProof.failure(altered, "schedule").should match(/expected ADRP|expected ADD/)
      altered = object.dup
      altered[reloc, 8].copy_from(object[reloc + 8, 8])
      AdamasV2::SchedulerObjectProof.failure(altered, "schedule").should eq("duplicate relocation")
      simple = scheduler_object(directory, "int schedule(int x) { return x; }").dup
      section = scheduler_text_header(simple)
      start = little.decode(UInt32, simple[section + 48, 4]).to_i
      little.encode(0x14000010_u32, simple[start, 4])
      AdamasV2::SchedulerObjectProof.failure(simple, "schedule").should eq("direct branch outside text")
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  it "fails closed on malformed headers, missing tables and truncated ranges" do
    directory = File.tempname("scheduler-proof")
    Dir.mkdir(directory, 0o700)
    begin
      good = scheduler_object(directory, "int schedule(int x) { return x + 1; }")
      AdamasV2::SchedulerObjectProof.failure(good[0, 31], "schedule").should_not be_nil
      AdamasV2::SchedulerObjectProof.failure(good[0, good.size - 1], "schedule").should_not be_nil
      [0, 4, 8, 12, 16, 20, 32, 36].each do |offset|
        damaged = good.dup
        4.times { |i| damaged[offset + i] = 0xff_u8 }
        AdamasV2::SchedulerObjectProof.failure(damaged, "schedule").should_not be_nil
      end
    ensure
      FileUtils.rm_rf(directory)
    end
  end
end
