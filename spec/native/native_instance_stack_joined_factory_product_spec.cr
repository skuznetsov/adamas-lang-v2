require "../support/native_instance_arc_product"

private alias JoinedFactoryProduct = AdamasV2::SpecSupport::ArcProduct
private JOINED_FACTORY_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"

private def check_joined_factory_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
  ir.scan(/call i32 @pthread_create\(/).size.should eq(1)
  ir.scan(/call i32 @pthread_join\(/).size.should eq(1)
end

describe "ProductCompiler factory results read by a joined worker" do
  {
    {"instance-stack-joined-factories", "10\n17\n17\n38\n17\n12\n13\n", 3},
    {"instance-bridge-invocation-identity", "17\n17\n72\n12\n", 2},
    {"instance-bridge-thread-forward", "17\n12\n", 1},
  }.each do |fixture, expected, outputs|
    it "keeps every caller slot of #{fixture} live through join" do
      project = File.join(__DIR__, "fixtures", fixture)
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("joined-factory") do |scratch|
        manifest = JoinedFactoryProduct.arc_manifest(scratch, JOINED_FACTORY_PROFILE)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        %w(debug release).each do |mode|
          output = File.join(scratch, mode)
          inspect = ->(optimized : String) { check_joined_factory_ir(optimized) }
          ir = JoinedFactoryProduct.arc_compile(project, output, manifest, mode,
            AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
            inspect_optimized: mode == "release" ? inspect : nil)
          check_joined_factory_ir(ir)
          main = ir.split("define i32 @main() {", 2).last
          main.scan(/%factory_result_\d+(?:_\d+)? = alloca i8, i64 \d+, align 8/).size.should eq(outputs)
          result = JoinedFactoryProduct.arc_run(output)
          result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
          result[:stdout].should eq(expected)
          result[:stderr].should be_empty
        end
      end
    end
  end

  it "keeps the collector when a joined program exceeds the frame limit" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-stack-joined-factories", "main.cr"))
    padding = (0...512).map { |i| "pad#{i} = Payload.new(1)" }.join("\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("joined-factory-limit") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source.sub("c = Payload.new(71)", "c = Payload.new(71)\n#{padding}"))
      manifest = JoinedFactoryProduct.arc_manifest(scratch, JOINED_FACTORY_PROFILE)
      output = File.join(scratch, "release")
      ir = JoinedFactoryProduct.arc_compile(project, output, manifest, "release",
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: true)
      ir.should contain("@GC_pthread_create(")
      result = JoinedFactoryProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq("10\n17\n17\n38\n17\n12\n13\n")
    end
  end
end
