require "spec"
require "json"
require "file_utils"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/scheduler/object_proof"
require "../support/toolchain_manifest"

private def scheduler_object(directory : String, source : String, common : Bool = false) : Bytes
  manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
  clang = manifest["tools"]["clang"]["path"].as_s
  path = File.join(directory, "probe.c")
  object = File.join(directory, "probe.o")
  File.write(path, source)
  args = ["-target", manifest["target"].as_s, "-O1", "-ffreestanding", "-fno-builtin",
          "-fno-stack-protector", "-fno-jump-tables", common ? "-fcommon" : "-fno-common", "-c", path, "-o", object]
  log = IO::Memory.new
  Process.run(clang, args, output: log, error: log).success?.should be_true, log.to_s
  File.read(object).to_slice
end

private def scheduler_text_header(bytes : Bytes) : Int32
  (0..(bytes.size - 80)).find do |i|
    bytes[i, 7] == "__text\0".to_slice && bytes[i + 16, 7] == "__TEXT\0".to_slice
  end.not_nil!
end

describe AdamasV2::SchedulerObjectProof do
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
