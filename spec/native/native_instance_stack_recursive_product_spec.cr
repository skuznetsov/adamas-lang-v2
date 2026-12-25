require "../support/native_instance_arc_product"

private alias RecursiveProduct = AdamasV2::SpecSupport::ArcProduct
private RECURSIVE_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private RECURSIVE_OUTPUT  = "11\n31\n21\n37\n32\n42\n37\n23\n23\n14\n11\n15\n"

private def check_recursive_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

describe "ProductCompiler stack graphs updated by recursive methods" do
  {
    {"instance-stack-recursive-update", RECURSIVE_OUTPUT, 5, 1},
    {"instance-bridge-recursive-retention", "37\n72\n", 3, 0},
  }.each do |fixture, expected, objects, outputs|
    it "matches Crystal without a collector in #{fixture}" do
      project = File.join(__DIR__, "fixtures", fixture)
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-recursive") do |scratch|
        manifest = RecursiveProduct.arc_manifest(scratch, RECURSIVE_PROFILE)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        %w(debug release).each do |mode|
          output = File.join(scratch, mode)
          inspect = ->(optimized : String) { check_recursive_ir(optimized) }
          ir = RecursiveProduct.arc_compile(project, output, manifest, mode,
            AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
            inspect_optimized: mode == "release" ? inspect : nil)
          check_recursive_ir(ir)
          ir.scan(/tail call i32 @/).size.should eq(2)
          main = ir.split("define i32 @main() {", 2).last
          main.scan(/%factory_result_\d+(?:_\d+)? = alloca i8, i64 \d+, align 8/).size.should eq(outputs)
          main.scan(/ = alloca i8, i64 \d+, align 8/).size.should eq(objects + outputs)
          result = RecursiveProduct.arc_run(output)
          result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
          result[:stdout].should eq(expected)
          result[:stderr].should be_empty
        end
      end
    end
  end

  it "keeps the collector when a recursive graph exceeds the frame limit" do
    source = File.read(File.join(__DIR__, "fixtures", "instance-bridge-recursive-retention", "main.cr"))
    padding = (0...256).map { |i| "pad#{i} = RecursionHolder.new(initial)" }.join("\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-recursive-limit") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source.sub("holder = ", "#{padding}\nholder = "))
      manifest = RecursiveProduct.arc_manifest(scratch, RECURSIVE_PROFILE)
      output = File.join(scratch, "release")
      ir = RecursiveProduct.arc_compile(project, output, manifest, "release",
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: true)
      ir.should contain("@GC_malloc(")
      result = RecursiveProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq("37\n72\n")
    end
  end
end
