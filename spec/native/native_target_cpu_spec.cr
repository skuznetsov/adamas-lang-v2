require "../support/native_instance_arc_product"

private alias ArcProduct = AdamasV2::SpecSupport::ArcProduct

module AdamasV2
  module SpecSupport::NativeToolCalls
    class_property log : Array({String, Array(String)})? = nil

    def self.record(&) : Array({String, Array(String)})
      calls = [] of {String, Array(String)}
      @@log = calls
      yield
      calls
    ensure
      @@log = nil
    end
  end

  class LLVMNativeInstanceBackend
    private def run_tool!(name : String, arguments : Array(String)) : Nil
      SpecSupport::NativeToolCalls.log.try &.<<({name, arguments})
      previous_def
    end
  end

  private class LLVMScalarBackend
    private def run!(name : String, args : Array(String)) : Nil
      SpecSupport::NativeToolCalls.log.try &.<<({name, args})
      previous_def
    end
  end
end

private def expect_baseline_cpu(calls : Array({String, Array(String)})) : Nil
  %w(opt llc).each do |tool|
    selected = calls.select { |name, _| name == tool }
    selected.size.should eq(1)
    arguments = selected.first.last
    arguments.select(&.starts_with?("-mcpu=")).should eq(["-mcpu=apple-m1"])
    # The field access benchmark reads the output path from the end.
    arguments[-2].should eq("-o")
  end
  calls.each do |name, arguments|
    arguments.any?(&.starts_with?("-mcpu=")).should be_false unless name.in?("opt", "llc")
  end
end

describe AdamasV2::NativeTargetCPU do
  it "selects a processor only for arm64 macOS" do
    %w(aarch64-apple-darwin25.6.0 arm64-apple-macosx26.0.0 arm64-apple-darwin).each do |triple|
      AdamasV2::NativeTargetCPU.tool_arguments(triple).should eq(["-mcpu=apple-m1"])
    end
    %w(
      x86_64-apple-darwin25.6.0 aarch64-unknown-linux-gnu arm64-apple-ios18.0.0
      arm64-apple-macosx26.0.0-macabi arm64e-apple-macosx26.0.0 xarm64-apple-darwin
    ).push("").each do |triple|
      AdamasV2::NativeTargetCPU.tool_arguments(triple).should be_empty
    end
  end

  it "names a processor known to the pinned LLVM" do
    tools = JSON.parse(File.read(ArcProduct::ARC_PRODUCT_MANIFEST))["tools"]
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("target-cpu") do |scratch|
      input = File.join(scratch, "input.ll")
      File.write(input, "target triple = \"arm64-apple-macosx26.0.0\"\ndefine void @f() {\n  ret void\n}\n")
      cpu = AdamasV2::NativeTargetCPU.tool_arguments("arm64-apple-macosx26.0.0")
      # Both tools exit successfully after ignoring an unknown processor.
      { {cpu, false}, {["-mcpu=apple-m0"], true} }.each do |arguments, rejected|
        {"opt" => ["-passes=verify"], "llc" => ["-filetype=obj"]}.each do |tool, options|
          errors = IO::Memory.new
          status = Process.run(tools[tool]["path"].as_s, arguments + options + [input, "-o", File.join(scratch, "output")], error: errors)
          status.success?.should be_true, errors.to_s
          errors.to_s.includes?("is not a recognized processor").should eq(rejected)
          errors.to_s.should be_empty unless rejected
        end
      end
    end
  end

  it "passes the processor from both backends in both modes" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("target-cpu-backends") do |scratch|
      manifest = ArcProduct.arc_manifest(scratch)
      source = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("native-spec", "mem://target-cpu", "root"), "1 + 2".to_slice,
      )
      %w(debug release).each do |mode|
        calls = AdamasV2::SpecSupport::NativeToolCalls.record do
          result = AdamasV2::NativeSliceCompiler.new(ArcProduct::ARC_PRODUCT_MANIFEST).compile(
            source, File.join(scratch, "scalar-#{mode}"), AdamasV2::PinnedCrystalProfileLock::TARGET, mode, true,
          )
          result.success?.should be_true, result.diagnostic.try(&.message)
        end
        expect_baseline_cpu(calls)

        calls = AdamasV2::SpecSupport::NativeToolCalls.record do
          ArcProduct.arc_compile(
            ArcProduct::ARC_THREAD_FIXTURE, File.join(scratch, "instance-#{mode}"), manifest, mode,
            AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          )
        end
        expect_baseline_cpu(calls)
      end
    end
  end
end
