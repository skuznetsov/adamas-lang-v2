require "../support/native_instance_arc_product"

private alias BorrowedProduct = AdamasV2::SpecSupport::ArcProduct
private alias BorrowedBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias BorrowedMode = AdamasV2::NativeInstanceOptimizationMode
private BORROWED_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private BORROWED_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-borrowed-links")
private BORROWED_OUTPUT  = "120\n23\n123\n140\n62\n323\n1023\n1040\n2023\n2023\n3023\n3004\n4003\n4023\n5004\n5023\n6060\n6023\n6010\n7023\n8005\n8\n2\n23\n40\n"

# Leaf takes 12 bytes, Branch, Tree and Node 16.
private BORROWED_SITES = [
  12, 16, 12,     # lend
  12, 16,         # reclaim
  12, 16, 16,     # deep
  12, 12, 16,     # settle
  12, 16, 16, 16, # agree
  12, 16, 16, 16, # differ
  12, 16, 16, 16, # differ_low
  12, 16,         # pick
  12, 12, 16, 12, # pick_nested
  12, 16,         # pick_both
  12, 16,         # pick_back
  12, 16,         # ignore
  16,             # same_class
]

private def check_borrowed_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def borrowed_compile(scratch : String, label : String, source : String) : String
  project = File.join(scratch, label)
  Dir.mkdir(project)
  File.write(File.join(project, "main.cr"), source)
  BorrowedProduct.arc_compile(project, File.join(scratch, "#{label}-out"), BorrowedProduct.arc_manifest(scratch, BORROWED_PROFILE),
    "debug", BorrowedMode::ElideLocalOwnership)
end

private def borrowed_refusal(scratch : String, label : String, source : String) : String
  message = expect_raises(Exception, "ARC product compilation failed") { borrowed_compile(scratch, label, source) }.message.not_nil!
  File.exists?(File.join(scratch, "#{label}-out")).should be_false
  message
end

describe "ProductCompiler links from method-local objects to a caller object" do
  it "matches Crystal without a collector" do
    BorrowedBridge.with_scratch("stack-borrowed") do |scratch|
      manifest = BorrowedProduct.arc_manifest(scratch, BORROWED_PROFILE)
      oracle = BorrowedBridge.run_pinned(BORROWED_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(BORROWED_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_borrowed_ir(optimized) }
        ir = BorrowedProduct.arc_compile(BORROWED_PROJECT, output, manifest, mode, BorrowedMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_borrowed_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).should eq([16, 12, 12])
        methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).should eq(BORROWED_SITES)
        result = BorrowedProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(BORROWED_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    BorrowedBridge.with_scratch("collector-borrowed") do |scratch|
      # A link to a caller object keeps the graph physical in every profile.
      # The number counts the getter calls left in methods. After a choice,
      # field tracking follows a path to a caller object only if every link
      # state ends there. The getters of differ, differ_low, pick and
      # pick_nested stay.
      cases = [
        {"scanned-instance-v1", BorrowedMode::Direct, BORROWED_SITES, 19},
        {"scanned-instance-v1", BorrowedMode::EmptySchedule, BORROWED_SITES, 19},
        {"scanned-instance-v1", BorrowedMode::ForwardLocalFields, BORROWED_SITES, 19},
        {"scanned-instance-v1", BorrowedMode::ElideLocalStores, BORROWED_SITES, 19},
        {"scanned-instance-v1", BorrowedMode::ScalarReplaceLocalFields, BORROWED_SITES, 6},
        {"virtual-scalar-locals-v1", BorrowedMode::ScalarReplaceLocalFields, BORROWED_SITES, 6},
        {"virtual-graph-locals-v1", BorrowedMode::ScalarReplaceLocalFields, BORROWED_SITES, 6},
        {"partial-graph-locals-v1", BorrowedMode::ScalarReplaceLocalFields, BORROWED_SITES, 6},
      ]
      cases.each do |profile, optimization, sites, getters|
        manifest = BorrowedProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = BorrowedProduct.arc_compile(BORROWED_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).should eq(sites), label
          methods.scan(/%projected_\w+ = call ptr /).size.should eq(getters), label
          result = BorrowedProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(BORROWED_OUTPUT), label
        end
      end
    end
  end

  it "refuses every other store of a parameter" do
    source = File.read(File.join(BORROWED_PROJECT, "main.cr"))
    BorrowedBridge.with_scratch("borrowed-refusal") do |scratch|
      put = "branch.put(leaf, 0)\n    own.add(1)"
      arms = ->(yes : String, no : String) { "if value > 3\n      #{yes}\n    else\n      #{no}\n    end" }
      {
        {"class", put, "own.add(1)\n    later = ::Node.new(1)\n    later.link(leaf, 0)", "requires an object of its parameter's class"},
        {"scalar", put, "branch.put(value, 0)\n    own.add(1)", "requires a fresh local receiver and a fresh local object or a reference parameter"},
        {"receiver", "item.link(other, 0)", "other.link(item, 0)", "requires a fresh local receiver"},
        {"self", "item.link(other, 0)", "item.link(self, 0)", "requires a fresh local receiver"},
        {"update", "branch.leaf(0).read(100)", "branch.leaf(0).add(100)", "projected scalar method must be a pure checked arithmetic leaf"},
        {"arm-class", put, "own.add(1)\n    later = ::Node.new(1)\n" + arms.call("later.link(leaf, 0)", "later.link(later, 0)"), "requires an object of its parameter's class"},
        {"arm-scalar", "branch.put(second, 0)", "branch.put(value, 0)", "requires a fresh local receiver and a fresh local object or a reference parameter"},
        {"arm-receiver", "item.link(other, 0)", arms.call("item.link(other, 0)", "other.link(item, 0)"), "requires a fresh local receiver"},
        {"arm-self", "item.link(other, 0)", arms.call("item.link(other, 0)", "item.link(self, 0)"), "requires a fresh local receiver"},
      }.each do |label, from, to, message|
        changed = source.sub(from, to)
        changed.should_not eq(source)
        borrowed_refusal(scratch, label, changed).should contain(message)
      end

      # The caller keeps the result of a factory, so this link would leave
      # the method.
      factory = source.sub("  # An allocation follows", <<-METHOD) + "puts(node.make(node, 3).read(0))\n"
        def make(other : ::Node, value : ::Int32) : ::Node
          item = ::Node.new(value)
          peer = ::Node.new(8)
          item.link(peer, 0)
          item
        end

        # An allocation follows
      METHOD
      borrowed_compile(scratch, "own-factory", factory).should contain("define ")
      borrowed_refusal(scratch, "factory", factory.sub("item.link(peer, 0)", "item.link(other, 0)"))
        .should contain("reference store requires a fresh local receiver and a fresh local object;")
      own_arms = arms.call("item.link(peer, 0)", "item.link(item, 0)")
      borrowed_compile(scratch, "own-arm-factory", factory.sub("item.link(peer, 0)", own_arms)).should contain("define ")
      {"item.link(peer, 0)", "item.link(item, 0)"}.each_with_index do |from, index|
        changed = factory.sub("item.link(peer, 0)", own_arms.sub(from, "item.link(other, 0)"))
        borrowed_refusal(scratch, "arm-factory-#{index}", changed)
          .should contain("reference store requires a fresh local receiver and a fresh local object;")
      end
    end
  end
end
