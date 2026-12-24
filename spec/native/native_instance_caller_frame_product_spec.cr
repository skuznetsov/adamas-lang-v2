require "../support/native_instance_arc_product"

private alias CallerFrameProduct = AdamasV2::SpecSupport::ArcProduct
private CALLER_FRAME_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private CALLER_FRAME_FIXTURE = File.join(__DIR__, "fixtures", "instance-bridge-method-allocation")
private CALLER_FRAME_OUTPUT  = "12\n38\n24\n"
private CALLER_SELF_FIXTURE  = File.join(__DIR__, "fixtures", "instance-caller-self")
private CALLER_SELF_OUTPUT   = "17\n11\n22\n23\n24\n"

private def check_caller_factory_frame(ir : String, object_bytes : Int32) : String
  ir.should_not contain("@GC_")
  ir.should_not contain("@malloc(")
  ir.should_not contain("@free(")
  ir.should_not contain("@adamas_arc_")
  ir.should_not contain("@adamas_atomic_")
  ir.should_not contain("%result_root")
  outputs = ir.scan(/%factory_result_(\d+) = alloca i8, i64 #{object_bytes}, align 8/).map(&.[1])
  outputs.size.should eq(2)
  outputs.uniq.size.should eq(2)
  calls = ir.scan(/call void @instance_method_\d+\([^\n]*ptr %factory_result_(\d+)\)/).map(&.[1])
  calls.should eq(outputs)
  factory = ir.scan(/define internal void @instance_method_\d+\(ptr %receiver, i32 %argument, ptr %result_storage\) \{\nentry:\n[^}]*\}/)
  factory.size.should eq(1)
  factory.first[0].should_not contain("alloca i8")
  factory.first[0]
end

private def check_caller_frame_product(fixture : String, expected : String, object_bytes : Int32, *, self_link : Bool) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("caller-frame-factory") do |scratch|
    manifest = CallerFrameProduct.arc_manifest(scratch, CALLER_FRAME_PROFILE)
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq(expected)
    %w(debug release).each do |mode|
      output = File.join(scratch, "elided-#{mode}")
      inspect = ->(optimized : String) do
        optimized.should_not contain("@GC_")
        optimized.should_not contain("@malloc(")
        optimized.should_not contain("@free(")
        optimized.should_not contain("atomicrmw")
        nil
      end
      ir = CallerFrameProduct.arc_compile(fixture, output, manifest, mode,
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
        inspect_optimized: mode == "release" ? inspect : nil)
      result = CallerFrameProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(oracle[:stdout])
      result[:stderr].should be_empty
      factory = check_caller_factory_frame(ir, object_bytes)
      factory.includes?("store ptr %result_storage,").should eq(self_link)
    end
  end
end

describe "ProductCompiler caller-owned storage for fresh factory results" do
  it "gives repeated returned objects distinct caller-frame slots" do
    check_caller_frame_product(CALLER_FRAME_FIXTURE, CALLER_FRAME_OUTPUT, 8, self_link: false)
  end

  it "keeps repeated self-linked factory results distinct through saved and rewired getters" do
    check_caller_frame_product(CALLER_SELF_FIXTURE, CALLER_SELF_OUTPUT, 16, self_link: true)
  end

  it "keeps self-linked factory results on GC without the stack profile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("caller-frame-self-fallback") do |scratch|
      manifest = CallerFrameProduct.arc_manifest(scratch)
      output = File.join(scratch, "fallback")
      ir = CallerFrameProduct.arc_compile(CALLER_SELF_FIXTURE, output, manifest, "debug",
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: true)
      ir.should contain("@GC_malloc(")
      ir.should_not contain("%factory_result_")
      ir.should_not contain("%result_storage")
      result = CallerFrameProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(CALLER_SELF_OUTPUT)
      result[:stderr].should be_empty
    end
  end

  it "keeps direct ownership on the collector path for factory allocation" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("caller-frame-factory-direct") do |scratch|
      manifest = CallerFrameProduct.arc_manifest(scratch, CALLER_FRAME_PROFILE)
      output = File.join(scratch, "direct")
      ir = CallerFrameProduct.arc_compile(CALLER_FRAME_FIXTURE, output, manifest, "debug",
        AdamasV2::NativeInstanceOptimizationMode::Direct, collector: true)
      ir.should contain("@GC_malloc(")
      ir.should_not contain("%factory_result_")
      result = CallerFrameProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(CALLER_FRAME_OUTPUT)
      result[:stderr].should be_empty
    end
  end

  it "ships the collector for the whole program when only the last result exceeds the limit" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("caller-frame-cap") do |scratch|
      manifest = CallerFrameProduct.arc_manifest(scratch, CALLER_FRAME_PROFILE)
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(CALLER_FRAME_FIXTURE, "main.cr"))
      padding = (0...509).map { |id| "p#{id} = Counter.new(1)" }.join("\n")
      File.write(File.join(project, "main.cr"), source.sub("second = owner.fresh", "#{padding}\nsecond = owner.fresh"))
      output = File.join(scratch, "fallback")
      ir = CallerFrameProduct.arc_compile(project, output, manifest, "release",
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: true)
      ir.should contain("@GC_malloc(")
      ir.should contain("%result_root")
      ir.should_not contain("%factory_result_")
      ir.should_not contain("%result_storage")
      result = CallerFrameProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(CALLER_FRAME_OUTPUT)
      result[:stderr].should be_empty
    end
  end
end
