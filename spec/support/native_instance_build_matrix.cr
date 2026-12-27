require "./native_instance_arc_product"
require "./native_instance_program"

# Compares one source with pinned Crystal in every native instance build.
module AdamasV2::SpecSupport::NativeInstanceBuildMatrix
  BUILDS = {
    {"hybrid-stack-v1", NativeInstanceOptimizationMode::ElideLocalOwnership},
    {"hybrid-arc-v1", NativeInstanceOptimizationMode::Direct},
    {"scanned-instance-v1", NativeInstanceOptimizationMode::Direct},
    {"scanned-instance-v1", NativeInstanceOptimizationMode::ElideLocalStores},
    {"scanned-instance-v1", NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
    {"virtual-graph-locals-v1", NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
    {"partial-graph-locals-v1", NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
  }

  def self.with_project(source : String, root : String = "main.cr", & : String, String ->) : Nil
    NativeInstanceBridge.with_scratch("build-matrix") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, root), source)
      yield scratch, project
    end
  end

  # Without output, Crystal must raise the error and each build must trap.
  # Without the oracle, the caller derives the output.
  # Counted objects without shared references need no collector. Collected
  # programs have no proof for the frame or for counts in any profile.
  def self.check(source : String, output : String?, modes = {"debug"}, *, error = "Arithmetic overflow (OverflowError)", stack = true, counted = false, collected = false, oracle = true, builds = BUILDS, root = "main.cr") : Nil
    with_project(source, root) do |scratch, project|
      if oracle
        pinned = NativeInstanceBridge.run_pinned(project, root)
        pinned[:success].should eq(!output.nil?), pinned[:stderr]
        if output
          pinned[:stdout].should eq(output)
        else
          pinned[:stderr].should contain(error)
        end
      end
      builds.each do |profile, optimization|
        modes.each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          binary = File.join(scratch, label)
          ArcProduct.arc_compile(project, binary, ArcProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}"), mode, optimization, root: root,
            collector: collected || !(profile == "hybrid-stack-v1" || (counted && profile == "hybrid-arc-v1")), inspect_optimized: ->(optimized : String) do
            optimized.should_not contain("@GC_")
            # LLVM merges an allocation with its zero fill into calloc.
            optimized.matches?(/@[mc]alloc\(/).should eq(!stack) if profile == "hybrid-stack-v1" && !collected
          end)
          result = ArcProduct.arc_run(binary)
          if output
            {result[:code], result[:stdout]}.should eq({0, output}), "#{label}: #{result[:signal]} #{result[:stderr]}"
          else
            result[:signal].should eq(Signal::TRAP), label
          end
        end
      end
    end
  end
end
