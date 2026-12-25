require "../support/native_instance_arc_product"

private alias ForwardingProduct = AdamasV2::SpecSupport::ArcProduct
private FORWARDING_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private FORWARDING_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-forwarded-locals")
private FORWARDING_OUTPUT  = "33\n21\n12\n121\n112\n17\n140\n43\n43\n10\n48\n12\n21\n"

private def check_forwarding_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

describe "ProductCompiler forwarded references beside method-local objects" do
  it "matches Crystal without a collector" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-forwarding") do |scratch|
      manifest = ForwardingProduct.arc_manifest(scratch, FORWARDING_PROFILE)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(FORWARDING_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(FORWARDING_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_forwarding_ir(optimized) }
        ir = ForwardingProduct.arc_compile(FORWARDING_PROJECT, output, manifest, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_forwarding_ir(ir)
        # Three objects and one factory result belong to main. Every private
        # object stays in the frame of the method that creates it.
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 \d+, align 8/).size.should eq(4)
        main.scan(/%factory_result_\d+ = alloca i8, i64 \d+, align 8/).size.should eq(1)
        methods.scan(/ = alloca i8, i64 \d+, align 8/).size.should eq(3)
        result = ForwardingProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(FORWARDING_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "keeps the collector without elision or above the frame limit" do
    source = File.read(File.join(FORWARDING_PROJECT, "main.cr"))
    padding = (0...512).map { |i| "pad#{i} = Payload.new(1)" }.join("\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-forwarding-limit") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source.sub("first = Payload.new(10)", "#{padding}\nfirst = Payload.new(10)"))
      manifest = ForwardingProduct.arc_manifest(scratch, FORWARDING_PROFILE)
      {
        {FORWARDING_PROJECT, AdamasV2::NativeInstanceOptimizationMode::Direct},
        {project, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership},
      }.each_with_index do |(root, optimization), index|
        output = File.join(scratch, "release-#{index}")
        ir = ForwardingProduct.arc_compile(root, output, manifest, "release", optimization, collector: true)
        ir.should contain("@GC_malloc(")
        result = ForwardingProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(FORWARDING_OUTPUT)
      end
    end
  end
end
