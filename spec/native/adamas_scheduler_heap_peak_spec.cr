require "json"
require "../support/hosted_cleanup"

private module SchedulerHeapPeakSpec
  ROOT = File.join(__DIR__, "fixtures/hosted_scheduler")
  alias Observation = NamedTuple(status: Int32, value: Int32, peak_bytes: Int64, allocations: UInt64,
    releases: UInt64, live_bytes: UInt64, requests: UInt64)

  def self.run(mode : String, fixture : String = "heap_peak.adm", release_dead_parent : Bool = false,
               include_failure : Bool = false) : NamedTuple(normal: Observation, failure: Observation?, explained_peak: Int64?)
    manifest_path = AdamasV2::SpecSupport.toolchain_manifest_path
    manifest = JSON.parse(File.read(manifest_path))
    sdk = manifest["sdk"]
    environment = {
      "DEVELOPER_DIR" => sdk["developer_dir"].as_s,
      "SDKROOT"       => sdk["path"].as_s,
    }

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-heap-peak") do |directory|
      root = File.join(directory, "main.adm")
      source = File.read(File.join(ROOT, fixture))
      if release_dead_parent
        source.scan(/      yield_now\(\)/).size.should eq(1)
        source = source.sub("      yield_now()", "      bytes.release")
      end
      File.write(root, source)
      snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory).run(root_path: root)
      snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)

      output = File.join(directory, "native")
      compiled = AdamasV2::NativeSliceCompiler.new(manifest_path)
        .compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
      compiled.success?.should be_true, compiled.diagnostic.try(&.message)
      paths = compiled.export_paths.not_nil!

      clang = manifest["tools"]["clang"]["path"].as_s
      link_arguments = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path="))
      interposer = File.join(ROOT, "heap_peak_interpose.c")
      library = File.join(directory, "heap_peak.dylib")
      log = IO::Memory.new
      dylib_arguments = link_arguments + %w(-std=c11 -Wall -Wextra -Werror -dynamiclib) +
                        [interposer, "-o", library]
      Process.run(clang, dylib_arguments, env: environment, output: log, error: log).success?.should be_true, log.to_s

      executable = File.join(directory, "heap_peak")
      client_arguments = link_arguments + %w(-std=c11 -x c -Wall -Wextra -Werror -I) +
                         [File.dirname(paths[:header_path]), File.join(ROOT, "heap_peak.c"), "-x", "none",
                          paths[:object_path], "-o", executable, library]
      log = IO::Memory.new
      Process.run(clang, client_arguments, env: environment, output: log, error: log).success?.should be_true, log.to_s

      normal = observe(executable)
      failure = include_failure ? observe(executable, true) : nil

      explained = AdamasV2::NativeSliceCompiler.new(manifest_path, scheduler_explain: true)
        .compile(snapshot, File.join(directory, "explain"), AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
      explained.success?.should be_true, explained.diagnostic.try(&.message)
      explained.export_paths.should be_nil
      peak = explained.explanation.not_nil!.heap.not_nil!.peak_bytes
      peak.should eq(normal[:peak_bytes])

      {normal: normal, failure: failure, explained_peak: peak}
    end
  end

  def self.observe(executable : String, fail_second : Bool = false) : Observation
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    arguments = fail_second ? ["fail-second"] : [] of String
    status = Process.run(executable, arguments, output: stdout, error: stderr)
    status.success?.should be_true, "heap witness exited #{status}: #{stderr}"
    fields = stdout.to_s.split
    fields.size.should eq(7)
    {status: fields[0].to_i32, value: fields[1].to_i32, peak_bytes: fields[2].to_i64,
     allocations: fields[3].to_u64, releases: fields[4].to_u64, live_bytes: fields[5].to_u64,
     requests: fields[6].to_u64}
  end
end

describe "hosted scheduler requested heap peak" do
  {"debug", "release"}.each do |mode|
    it "releases a formatted UInt64 on cancellation before a fallible decimal request in #{mode}" do
      run = SchedulerHeapPeakSpec.run(mode, "heap_peak_format_cancel.adm", include_failure: true)
      result = run[:normal]
      result[:value].should eq(20 + 45 + 52 + 50)
      run[:explained_peak].should eq(20_i64)
      failed = run[:failure].not_nil!
      failed[:value].should eq(-3)
      {result, failed}.each do |observation|
        observation[:peak_bytes].should eq(20_i64)
        observation[:requests].should eq(2_u64)
        observation[:allocations].should eq(observation[:releases])
        observation[:live_bytes].should eq(0_u64)
      end
    end

    it "charges a moved UTF-8 owner once alongside a binary copy in #{mode}" do
      run = SchedulerHeapPeakSpec.run(mode, "heap_peak_pairs.adm", include_failure: true)
      result = run[:normal]
      result[:value].should eq(9 + 195 + 128 + 255 + 3)
      result[:peak_bytes].should eq(12_i64)
      run[:explained_peak].should eq(result[:peak_bytes])
      failed = run[:failure].not_nil!
      failed[:value].should eq(-3)
      failed[:peak_bytes].should eq(9_i64)
      {result, failed}.each do |observation|
        observation[:requests].should eq(2_u64)
        observation[:allocations].should eq(observation[:releases])
        observation[:live_bytes].should eq(0_u64)
      end
    end

    it "releases the encoded owner on cancellation before try-copy in #{mode}" do
      run = SchedulerHeapPeakSpec.run(mode, "heap_peak_pair_cancel.adm", include_failure: true)
      result = run[:normal]
      result[:value].should eq(9 + 255)
      run[:explained_peak].should eq(9_i64)
      failed = run[:failure].not_nil!
      failed[:value].should eq(-2)
      {result, failed}.each do |observation|
        observation[:peak_bytes].should eq(9_i64)
        observation[:requests].should eq(2_u64)
        observation[:allocations].should eq(observation[:releases])
        observation[:live_bytes].should eq(0_u64)
      end
    end

    it "matches the gated child and parent live-byte peak in #{mode}" do
      run = SchedulerHeapPeakSpec.run(mode)
      result = run[:normal]
      result[:value].should eq(63)
      result[:peak_bytes].should eq(56_i64)
      result[:allocations].should eq(3_u64)
      result[:releases].should eq(3_u64)
      result[:live_bytes].should eq(0_u64)
      run[:explained_peak].should eq(result[:peak_bytes])
    end

    it "preserves the tail result while releasing a dead parent buffer before the child allocation in #{mode}" do
      baseline_run = SchedulerHeapPeakSpec.run(mode, "heap_peak_dead_owner.adm", include_failure: true)
      released_run = SchedulerHeapPeakSpec.run(mode, "heap_peak_dead_owner.adm", true, true)
      baseline = baseline_run[:normal]
      released = released_run[:normal]

      released[:status].should eq(baseline[:status])
      baseline[:value].should eq(56)
      released[:value].should eq(baseline[:value])
      baseline[:peak_bytes].should eq(56_i64)
      released[:peak_bytes].should eq(37_i64)
      {baseline, released}.each do |result|
        result[:allocations].should eq(2_u64)
        result[:releases].should eq(2_u64)
        result[:live_bytes].should eq(0_u64)
        result[:requests].should eq(2_u64)
      end
      baseline_run[:explained_peak].should eq(baseline[:peak_bytes])
      released_run[:explained_peak].should eq(released[:peak_bytes])

      baseline_oom = baseline_run[:failure].not_nil!
      released_oom = released_run[:failure].not_nil!
      baseline_oom[:status].should eq(baseline[:status])
      released_oom[:status].should eq(baseline_oom[:status])
      baseline_oom[:value].should eq(37 - 19) # The typed OutOfMemory payload reaches the caller.
      released_oom[:value].should eq(baseline_oom[:value])
      baseline_oom[:peak_bytes].should eq(37_i64)
      released_oom[:peak_bytes].should eq(37_i64)
      {baseline_oom, released_oom}.each do |result|
        result[:requests].should eq(2_u64)
        result[:allocations].should eq(1_u64)
        result[:releases].should eq(1_u64)
        result[:live_bytes].should eq(0_u64)
      end
    end
  end
end
