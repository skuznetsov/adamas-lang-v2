require "../support/native_instance_arc_product"

private alias HolderProduct = AdamasV2::SpecSupport::ArcProduct
private alias HolderBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias HolderMode = AdamasV2::NativeInstanceOptimizationMode
private HOLDER_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private HOLDER_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-pure-holders")
private HOLDER_OUTPUT  = "120\n23\n123\n233\n341\n451\n504\n550\n604\n623\n61\n23\n"

# Leaf takes 12 bytes, Pouch 16, Crate 24.
private HOLDER_SITES = [
  16,         # borrow
  12, 16,     # beside
  12, 16,     # inside
  12, 16, 24, # deep
  12, 12, 16, # choose
  12, 16,     # differ
  12, 16,     # unread
]

# A closed graph needs no storage. A link to a caller object keeps it.
private HOLDER_PHYSICAL = [
  16,     # borrow
  12, 16, # beside
  12, 16, # differ
]

private def check_holder_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

describe "ProductCompiler method-local objects without an Int32 field" do
  it "matches Crystal without a collector" do
    HolderBridge.with_scratch("stack-holder") do |scratch|
      manifest = HolderProduct.arc_manifest(scratch, HOLDER_PROFILE)
      oracle = HolderBridge.run_pinned(HOLDER_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(HOLDER_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_holder_ir(optimized) }
        ir = HolderProduct.arc_compile(HOLDER_PROJECT, output, manifest, mode, HolderMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_holder_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).should eq([8, 12])
        methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).should eq(HOLDER_SITES)
        result = HolderProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(HOLDER_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    HolderBridge.with_scratch("collector-holder") do |scratch|
      # The number counts the getter calls left in methods. Only one arm of
      # differ leads to the caller's object, so its getter stays.
      cases = [
        {"scanned-instance-v1", HolderMode::Direct, HOLDER_SITES, 7},
        {"scanned-instance-v1", HolderMode::EmptySchedule, HOLDER_SITES, 7},
        {"scanned-instance-v1", HolderMode::ForwardLocalFields, HOLDER_SITES, 7},
        {"scanned-instance-v1", HolderMode::ElideLocalStores, HOLDER_SITES, 7},
        {"scanned-instance-v1", HolderMode::ScalarReplaceLocalFields, HOLDER_SITES, 1},
        {"virtual-scalar-locals-v1", HolderMode::ScalarReplaceLocalFields, HOLDER_SITES, 1},
        {"virtual-graph-locals-v1", HolderMode::ScalarReplaceLocalFields, HOLDER_PHYSICAL, 1},
        {"partial-graph-locals-v1", HolderMode::ScalarReplaceLocalFields, HOLDER_PHYSICAL, 1},
      ]
      cases.each do |profile, optimization, sites, getters|
        manifest = HolderProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = HolderProduct.arc_compile(HOLDER_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).should eq(sites), label
          methods.scan(/%projected_\w+ = call ptr /).size.should eq(getters), label
          result = HolderProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(HOLDER_OUTPUT), label
        end
      end
    end
  end
end
