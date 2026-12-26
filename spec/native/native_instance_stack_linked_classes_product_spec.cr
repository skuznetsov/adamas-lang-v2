require "../support/native_instance_arc_product"

private alias LinkedProduct = AdamasV2::SpecSupport::ArcProduct
private alias LinkedBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias LinkedMode = AdamasV2::NativeInstanceOptimizationMode
private LINKED_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private LINKED_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-linked-classes")
private LINKED_OUTPUT  = "142\n51\n5\n265\n370\n3\n20\n30\n"

# Leaf takes 12 bytes and Branch 24: swap, choose, share and ring in order.
private LINKED_SITES = [24, 12, 24, 12, 12, 24, 24, 12, 24, 24, 12]

private def check_linked_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def linked_compile(scratch : String, label : String, source : String) : String
  project = File.join(scratch, label)
  Dir.mkdir(project)
  File.write(File.join(project, "main.cr"), source)
  LinkedProduct.arc_compile(project, File.join(scratch, "#{label}-out"), LinkedProduct.arc_manifest(scratch, LINKED_PROFILE),
    "debug", LinkedMode::ElideLocalOwnership)
end

private def linked_refusal(scratch : String, label : String, source : String) : String
  message = expect_raises(Exception, "ARC product compilation failed") { linked_compile(scratch, label, source) }.message.not_nil!
  File.exists?(File.join(scratch, "#{label}-out")).should be_false
  message
end

describe "ProductCompiler links between method-local objects of different classes" do
  it "matches Crystal without a collector" do
    LinkedBridge.with_scratch("stack-linked") do |scratch|
      manifest = LinkedProduct.arc_manifest(scratch, LINKED_PROFILE)
      oracle = LinkedBridge.run_pinned(LINKED_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(LINKED_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_linked_ir(optimized) }
        ir = LinkedProduct.arc_compile(LINKED_PROJECT, output, manifest, mode, LinkedMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_linked_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).should eq([8, 12, 12, 24])
        methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).should eq(LINKED_SITES)
        result = LinkedProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(LINKED_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    LinkedBridge.with_scratch("collector-linked") do |scratch|
      # Each Branch starts with the caller's Leaf, so no graph is closed and
      # every object stays physical in the virtual profiles too. The number
      # counts the getter calls left in methods. Only scalar replacement
      # follows reference fields.
      cases = [
        {"scanned-instance-v1", LinkedMode::Direct, 12},
        {"scanned-instance-v1", LinkedMode::EmptySchedule, 12},
        {"scanned-instance-v1", LinkedMode::ForwardLocalFields, 12},
        {"scanned-instance-v1", LinkedMode::ElideLocalStores, 12},
        {"scanned-instance-v1", LinkedMode::ScalarReplaceLocalFields, 0},
        {"virtual-scalar-locals-v1", LinkedMode::ScalarReplaceLocalFields, 0},
        {"virtual-graph-locals-v1", LinkedMode::ScalarReplaceLocalFields, 0},
        {"partial-graph-locals-v1", LinkedMode::ScalarReplaceLocalFields, 0},
      ]
      cases.each do |profile, optimization, getters|
        manifest = LinkedProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = LinkedProduct.arc_compile(LINKED_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).should eq(LINKED_SITES), label
          methods.scan(/%projected_\w+ = call ptr /).size.should eq(getters), label
          result = LinkedProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(LINKED_OUTPUT), label
        end
      end
    end
  end

  it "refuses an object that is not of the parameter's class" do
    source = File.read(File.join(LINKED_PROJECT, "main.cr"))
    LinkedBridge.with_scratch("linked-refusal") do |scratch|
      wrong = "requires an object of its parameter's class"
      linked_refusal(scratch, "leaf", source.sub("a.link(b, 0)", "a.link(own, 0)")).should contain(wrong)
      linked_refusal(scratch, "branch", source.sub("b.put(own, 0)", "b.put(a, 0)")).should contain(wrong)
      linked_refusal(scratch, "then", source.sub("branch.put(first, 0)", "branch.put(branch, 0)")).should contain(wrong)
      linked_refusal(scratch, "else", source.sub("branch.put(second, 0)", "branch.put(branch, 0)")).should contain(wrong)
      linked_refusal(scratch, "receiver", source.sub("b.put(own, 0)", "own.put(own, 0)"))
        .should contain("expected an exact local reference setter")
      linked_refusal(scratch, "formal", source.sub("b.put(own, 0)", "b.put(leaf, 0)"))
        .should contain("reference store requires two fresh local objects")
    end
  end
end
