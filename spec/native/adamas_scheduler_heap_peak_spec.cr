require "json"
require "../support/hosted_cleanup"

private module SchedulerHeapPeakSpec
  ROOT = File.join(__DIR__, "fixtures/hosted_scheduler")

  def self.run(mode : String) : NamedTuple(peak_bytes: Int64, allocations: UInt64, releases: UInt64,
    live_bytes: UInt64, explained_peak: Int64?)
    manifest_path = AdamasV2::SpecSupport.toolchain_manifest_path
    manifest = JSON.parse(File.read(manifest_path))
    sdk = manifest["sdk"]
    environment = {
      "DEVELOPER_DIR" => sdk["developer_dir"].as_s,
      "SDKROOT"       => sdk["path"].as_s,
    }

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-heap-peak") do |directory|
      root = File.join(directory, "main.adm")
      File.write(root, File.read(File.join(ROOT, "heap_peak.adm")))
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

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(executable, output: stdout, error: stderr)
      status.success?.should be_true, "heap witness exited #{status}: #{stderr}"
      fields = stdout.to_s.split
      fields.size.should eq(4)
      observed_peak = fields[0].to_i64
      allocations = fields[1].to_u64
      releases = fields[2].to_u64
      live_bytes = fields[3].to_u64

      explained = AdamasV2::NativeSliceCompiler.new(manifest_path, scheduler_explain: true)
        .compile(snapshot, File.join(directory, "explain"), AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
      explained.success?.should be_true, explained.diagnostic.try(&.message)
      explained.export_paths.should be_nil
      peak = explained.explanation.not_nil!.heap.not_nil!.peak_bytes
      peak.should eq(observed_peak)

      {peak_bytes: observed_peak, allocations: allocations, releases: releases,
       live_bytes: live_bytes, explained_peak: peak}
    end
  end
end

describe "hosted scheduler requested heap peak" do
  {"debug", "release"}.each do |mode|
    it "matches the gated child and parent live-byte peak in #{mode}" do
      result = SchedulerHeapPeakSpec.run(mode)
      result[:peak_bytes].should eq(56_i64)
      result[:allocations].should eq(3_u64)
      result[:releases].should eq(3_u64)
      result[:live_bytes].should eq(0_u64)
      result[:explained_peak].should eq(result[:peak_bytes])
    end
  end
end
