require "../support/native_instance_arc_product"

private alias BuiltProduct = AdamasV2::SpecSupport::ArcProduct
private alias BuiltBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias BuiltMode = AdamasV2::NativeInstanceOptimizationMode
private BUILT_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private BUILT_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-built-graphs")
private BUILT_OUTPUT  = "142\n73\n31\n21\n75\n16\n320\n20\n"

# Leaf takes 12 bytes, Branch 24, Tree and Crate 16, Pair 32.
private BUILT_SITES = [
  12, 24, 16,     # deep
  12, 24, 16, 12, # replace
  12, 12, 12, 24, # choose
  12, 12, 32, 32, # pair
  12, 16,         # crate
  24, 16,         # borrow
]

private def check_built_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def built_compile(scratch : String, label : String, source : String) : String
  project = File.join(scratch, label)
  Dir.mkdir(project)
  File.write(File.join(project, "main.cr"), source)
  BuiltProduct.arc_compile(project, File.join(scratch, "#{label}-out"), BuiltProduct.arc_manifest(scratch, BUILT_PROFILE),
    "debug", BuiltMode::ElideLocalOwnership)
end

private def built_refusal(scratch : String, label : String, source : String) : String
  message = expect_raises(Exception, "ARC product compilation failed") { built_compile(scratch, label, source) }.message.not_nil!
  File.exists?(File.join(scratch, "#{label}-out")).should be_false
  message
end

describe "ProductCompiler graphs built from method-local objects" do
  it "matches Crystal without a collector" do
    BuiltBridge.with_scratch("stack-built") do |scratch|
      manifest = BuiltProduct.arc_manifest(scratch, BUILT_PROFILE)
      oracle = BuiltBridge.run_pinned(BUILT_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(BUILT_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_built_ir(optimized) }
        ir = BuiltProduct.arc_compile(BUILT_PROJECT, output, manifest, mode, BuiltMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_built_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).should eq([8, 12])
        methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).should eq(BUILT_SITES)
        result = BuiltProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(BUILT_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    BuiltBridge.with_scratch("collector-built") do |scratch|
      # Four graphs are closed, so the graph profiles need no objects for them.
      # Crate has no Int32 field, which excludes it from field tracking, and
      # borrow reaches the caller's Leaf.
      open = [12, 16, 24, 16]
      # The number counts the getter calls left in methods.
      cases = [
        {"scanned-instance-v1", BuiltMode::Direct, BUILT_SITES, 13},
        {"scanned-instance-v1", BuiltMode::EmptySchedule, BUILT_SITES, 13},
        {"scanned-instance-v1", BuiltMode::ForwardLocalFields, BUILT_SITES, 13},
        {"scanned-instance-v1", BuiltMode::ElideLocalStores, BUILT_SITES, 13},
        {"scanned-instance-v1", BuiltMode::ScalarReplaceLocalFields, BUILT_SITES, 1},
        {"virtual-scalar-locals-v1", BuiltMode::ScalarReplaceLocalFields, BUILT_SITES, 1},
        {"virtual-graph-locals-v1", BuiltMode::ScalarReplaceLocalFields, open, 1},
        {"partial-graph-locals-v1", BuiltMode::ScalarReplaceLocalFields, open, 1},
      ]
      cases.each do |profile, optimization, sites, getters|
        manifest = BuiltProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = BuiltProduct.arc_compile(BUILT_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).should eq(sites), label
          methods.scan(/%projected_\w+ = call ptr /).size.should eq(getters), label
          result = BuiltProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(BUILT_OUTPUT), label
        end
      end
    end
  end

  it "refuses an argument that is not an earlier object of the field's class" do
    source = File.read(File.join(BUILT_PROJECT, "main.cr"))
    BuiltBridge.with_scratch("built-refusal") do |scratch|
      wrong = "an earlier local object of its class or a decimal Int32 literal"
      built_refusal(scratch, "class", source.sub("::Tree.new(8, branch)", "::Tree.new(8, own)")).should contain(wrong)
      built_refusal(scratch, "scalar", source.sub("::Branch.new(7, own)", "::Branch.new(own, own)")).should contain(wrong)
      built_refusal(scratch, "single", source.sub("::Tree.new(8, branch)", "::Crate.new(branch)")).should contain(wrong)
      built_refusal(scratch, "later", source.sub("::Branch.new(7, first)", "::Branch.new(7, second)")).should contain(wrong)
      built_refusal(scratch, "itself", source.sub("::Branch.new(7, own)", "::Branch.new(7, branch)"))
        .should contain("is read before initialization")
    end
  end
end
