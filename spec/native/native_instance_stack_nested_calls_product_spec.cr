require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias NestedProduct = AdamasV2::SpecSupport::ArcProduct
private alias NestedBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias NestedMode = AdamasV2::NativeInstanceOptimizationMode
private NESTED_PROFILE  = "bdwgc-8.2.12-hybrid-stack-v1"
private NESTED_PROJECT  = File.join(__DIR__, "fixtures", "instance-stack-nested-calls")
private NESTED_OBSERVER = File.join(__DIR__, "fixtures", "instance-nested-roots.c")
private NESTED_OUTPUT   = "142\n73\n10\n12\n34\n10\n50\n"

# Leaf and Node take 8 bytes, Tail 12 and Cell 16.
private NESTED_SITES = {
  "deep" => [16, 16], "work" => [8, 16], "pair" => [8, 8], "siblings" => [8],
  "one" => [12], "chain" => [16], "last" => [8],
}

private def check_nested_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def nested_root_manifest(scratch : String, policy : String) : String
  document = JSON.parse(File.read(NestedProduct::ARC_PRODUCT_MANIFEST))
  document["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-#{policy}")
  path = File.join(scratch, "#{policy}.json")
  File.write(path, document.to_json)
  path
end

# The verifier accepts a call with a wrong argument list, so compare each
# nested call with its definition.
private def check_nested_root_arguments(ir : String) : Nil
  types = ->(list : String) { list.split(", ").map(&.split(' ').first) }
  definitions = ir.scan(/^define internal i32 @(\w+)\(([^)]*)\) \{/m).to_h { |line| {line[1], types.call(line[2])} }
  calls = ir.scan(/ = call i32 @(instance_method_\d+)\(([^)]*)\)/)
  calls.should_not be_empty
  calls.each { |call| types.call(call[2]).should eq(definitions[call[1]]), call[0] }
end

private def nested_project(scratch : String, label : String, source : String) : String
  project = File.join(scratch, label)
  Dir.mkdir(project)
  File.write(File.join(project, "main.cr"), source)
  project
end

private def nested_refusal(scratch : String, label : String, source : String) : String
  project = nested_project(scratch, label, source)
  output = File.join(scratch, "#{label}-out")
  message = expect_raises(Exception, "ARC product compilation failed") do
    NestedProduct.arc_compile(project, output, NestedProduct.arc_manifest(scratch, NESTED_PROFILE), "debug",
      NestedMode::ElideLocalOwnership)
  end.message.not_nil!
  File.exists?(output).should be_false
  message
end

private def with_nested_plan(source : String, profile : String = NESTED_PROFILE, policy : String? = nil, & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  NestedBridge.with_scratch("nested-plan") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "nested-plan")
    manifest = policy ? nested_root_manifest(scratch, policy) : NestedProduct.arc_manifest(scratch, profile)
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(manifest)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
end

# Every method calls the next one twice. The number of call paths doubles at
# each level, so a walk that repeats shared targets cannot finish.
# With `skip`, the first method reaches that level directly before it starts
# the long path.
private def nested_ladder(depth : Int32, skip : Int32? = nil) : String
  methods = (0...depth).map do |level|
    calls = level == depth - 1 ? "made.read(1)" : "made.step#{level + 1}(1)\n    made.step#{level + 1}(2)"
    calls = "made.step#{skip}(3)\n    #{calls}" if skip && level == 0
    "  def step#{level}(value : ::Int32) : ::Int32\n    made = ::Node.new(value)\n    #{calls}\n  end\n"
  end
  <<-CRYSTAL
    class Node
      def initialize(@value : ::Int32)
      end

      def read(delta : ::Int32) : ::Int32
        @value + delta
      end

    #{methods.join("\n")}
    end

    node = Node.new(1)
    puts(node.step0(2))
    CRYSTAL
end

describe "ProductCompiler nested calls of allocating methods" do
  it "matches Crystal without a collector" do
    NestedBridge.with_scratch("stack-nested") do |scratch|
      manifest = NestedProduct.arc_manifest(scratch, NESTED_PROFILE)
      oracle = NestedBridge.run_pinned(NESTED_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(NESTED_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_nested_ir(optimized) }
        ir = NestedProduct.arc_compile(NESTED_PROJECT, output, manifest, mode, NestedMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_nested_ir(ir)
        ir.should_not contain("%result_root")
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 \d+, align 8/).size.should eq(2)
        methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).sort.should eq(NESTED_SITES.values.flatten.sort)
        result = NestedProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(NESTED_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    NestedBridge.with_scratch("collector-nested") do |scratch|
      # A method becomes virtual only if it makes no nested allocating call.
      callers = NESTED_SITES.reject("pair", "one")
      cases = [
        {"scanned-instance-v1", NestedMode::Direct, NESTED_SITES},
        {"scanned-instance-v1", NestedMode::EmptySchedule, NESTED_SITES},
        {"scanned-instance-v1", NestedMode::ForwardLocalFields, NESTED_SITES},
        {"scanned-instance-v1", NestedMode::ElideLocalStores, NESTED_SITES},
        {"scanned-instance-v1", NestedMode::ScalarReplaceLocalFields, NESTED_SITES},
        {"virtual-scalar-locals-v1", NestedMode::ScalarReplaceLocalFields, callers},
        {"partial-graph-locals-v1", NestedMode::ScalarReplaceLocalFields, callers},
      ]
      cases.each do |profile, optimization, sites|
        manifest = NestedProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = NestedProduct.arc_compile(NESTED_PROJECT, output, manifest, mode, optimization, collector: true)
          check_nested_root_arguments(ir)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).sort.should eq(sites.values.flatten.sort), label
          result = NestedProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(NESTED_OUTPUT), label
        end
      end
    end
  end

  it "keeps every caller object rooted through a collection in a callee" do
    NestedBridge.with_scratch("nested-roots") do |scratch|
      host = NestedBridge.compile_probe_host(scratch, NESTED_OBSERVER, NestedProduct::ARC_PRODUCT_MANIFEST)
      # Policies that reuse slots need only main's two objects plus the widest
      # call. The others give every call its own range.
      cases = [
        {"store-reload-after-may-collect-v1", 20}, {"publish-once-v2", 20}, {"last-use-v3", 20}, {"reuse-v4", 8},
        {"graph-v5", 8}, {"component-reuse-v11", 8}, {"offset-reuse-v16", 8},
      ]
      cases.each do |policy, slots|
        manifest = nested_root_manifest(scratch, policy)
        {false, true}.each do |overlap|
          next if overlap && policy != "publish-once-v2"
          %w(debug release).each do |mode|
            label = "#{mode}-#{policy}-#{overlap}"
            transform = ->(ir : String) do
              count = ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1]
              count.to_i.should eq(slots), policy
              if overlap
                # Let a callee reuse its caller's own slots.
                changed = ir.gsub(/(%nested_root_\d+ = getelementptr inbounds ptr, ptr %result_root, i64) \d+/, "\\1 0")
                changed.should_not eq(ir)
                ir = changed
              end
              ir = ir.sub("define i32 @main() {", "define i32 @adamas_spec_program() {").gsub("@GC_malloc(", "@adamas_spec_allocate(")
              ir + "\ndefine ptr @adamas_spec_root_slots() {\n  ret ptr @instance_roots\n}\n" \
                   "\ndefine i64 @adamas_spec_root_count() {\n  ret i64 #{count}\n}\n"
            end
            output = File.join(scratch, label)
            NestedProduct.arc_compile(NESTED_PROJECT, output, manifest, mode, NestedMode::Direct,
              transform: transform, observer: host, collector: true)
            result = NestedProduct.arc_run(output)
            if overlap
              result[:code].should eq(9), "#{label}: #{result[:stderr]}"
              result[:stderr].should contain("missing root")
            else
              result[:code].should eq(0), "#{label}: #{result[:stderr]}"
              result[:stdout].should eq(NESTED_OUTPUT), label
            end
          end
        end
      end
    end
  end

  it "reserves the caller's own roots plus the widest callee" do
    with_nested_plan(File.read(File.join(NESTED_PROJECT, "main.cr")), "bdwgc-8.2.12-scanned-instance-v1") do |plan|
      widths = plan.method_irs.select(&.allocation).to_h { |ir| {ir.method.name, {ir.allocation_count, ir.root_slot_count}} }
      widths.should eq({
        "pair" => {2, 2}, "one" => {1, 1}, "work" => {2, 4}, "deep" => {2, 6},
        "siblings" => {1, 3}, "chain" => {1, 5}, "last" => {1, 2},
      })
      plan.root_slot_count.should eq(2 + 6 + 3 + 5 + 2 + 2)
      slots = plan.program.invocations.compact_map { |call| plan.invocation_root_slot(call.result_id) }
      slots.should eq([2, 8, 11, 16, 18])
    end
  end

  it "reloads the nested roots too under the original root policy" do
    NestedBridge.with_scratch("nested-reload") do |scratch|
      ir = NestedProduct.arc_compile(NESTED_PROJECT, File.join(scratch, "out"),
        nested_root_manifest(scratch, "store-reload-after-may-collect-v1"), "debug", NestedMode::Direct, collector: true)
      main = ir.split("define i32 @main() {", 2)[1]
      bounds = main.scan(/call void @instance_reload_roots\(i64 (\d+)\)/).map(&.[1].to_i)
      inline = main.scan(/%post_root_(\w+)_(\d+) = /).group_by(&.[1]).map { |_, loads| loads.size }
      (inline + bounds).should eq([1, 2, 8, 11, 16, 18, 20])
    end
  end

  it "clears every root of a finished call once" do
    NestedBridge.with_scratch("nested-release") do |scratch|
      %w(last-use-v3 reuse-v4 graph-v5 component-reuse-v11 offset-reuse-v16).each do |policy|
        ir = NestedProduct.arc_compile(NESTED_PROJECT, File.join(scratch, policy),
          nested_root_manifest(scratch, policy), "debug", NestedMode::Direct, collector: true)
        main = ir.split("define i32 @main() {", 2)[1]
        main.scan(/store volatile ptr null, ptr /).size.should eq(20), policy
      end
    end
    # A failed graph replay would fall back to the coarser schedule.
    with_nested_plan(File.read(File.join(NESTED_PROJECT, "main.cr")), policy: "graph-v5") do |plan|
      exact = AdamasV2::NativeInstanceGraphLifetime.releases(plan).not_nil!
      exact.values.flatten.sort.should eq((0...20).to_a)
    end
  end

  it "charges the deepest call path once at the exact frame limit" do
    source = File.read(File.join(NESTED_PROJECT, "main.cr"))
    # deep keeps 32 bytes, work 24 and pair 16. The second call of work
    # reuses the space of the first.
    {501 => false, 502 => true}.each do |padding, collector|
      objects = (0...padding).map { |i| "p#{i} = Node.new(1)" }.join("\n")
      expanded = source.sub("node = Node.new(10)", "#{objects}\nnode = Node.new(10)")
      with_nested_plan(expanded) do |plan|
        proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        if collector
          proof.should be_nil
        else
          frame = proof.as(AdamasV2::NativeInstanceMainFrame)
          frame.method_frame_bytes.should eq(72_u64)
          frame.bytes.should eq(4024_u64)
        end
      end
    end
  end

  it "runs on the collector when only the nested call exceeds the limit" do
    source = File.read(File.join(NESTED_PROJECT, "main.cr"))
    objects = (0...502).map { |i| "p#{i} = Node.new(1)" }.join("\n")
    NestedBridge.with_scratch("nested-limit") do |scratch|
      project = nested_project(scratch, "project", source.sub("node = Node.new(10)", "#{objects}\nnode = Node.new(10)"))
      output = File.join(scratch, "out")
      NestedProduct.arc_compile(project, output, NestedProduct.arc_manifest(scratch, NESTED_PROFILE), "debug",
        NestedMode::ElideLocalOwnership, collector: true).should contain("@GC_malloc(")
      result = NestedProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(NESTED_OUTPUT)
    end
  end

  it "keeps the collector when a class that only a nested callee creates has a finalizer" do
    source = File.read(File.join(NESTED_PROJECT, "main.cr"))
      .sub("class Tail\n", "class Tail\n  def finalize : ::Int32\n    1\n  end\n\n")
    with_nested_plan(source) do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_nil
    end
  end

  it "visits a shared callee once and limits the depth" do
    with_nested_plan(nested_ladder(64)) do |plan|
      plan.method_irs.count(&.allocation).should eq(64)
      plan.root_slot_count.should eq(65)
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.method_frame_bytes.should eq(512_u64)
      AdamasV2::LLVMNativeInstanceEmitter.emit(plan, NestedMode::ElideLocalOwnership).should_not contain("@GC_")
    end
    expect_raises(Exception, "allocating methods nest more than 64 calls deep") do
      with_nested_plan(nested_ladder(65)) { }
    end
    # The short path must not hide the depth of a target it shares.
    with_nested_plan(nested_ladder(64, skip: 32)) { |plan| plan.root_slot_count.should eq(65) }
    expect_raises(Exception, "allocating methods nest more than 64 calls deep") do
      with_nested_plan(nested_ladder(65, skip: 32)) { }
    end
  end

  it "refuses recursion and nested allocation outside a direct scalar call" do
    source = File.read(File.join(NESTED_PROJECT, "main.cr"))
    NestedBridge.with_scratch("nested-refusal") do |scratch|
      nested_refusal(scratch, "mutual", source.sub("made = ::Tail.new(1, value)\n    made.add(5)", "made = ::Leaf.new(value)\n    made.other(5)\n  end\n\n  def other(value : ::Int32) : ::Int32\n    made = ::Leaf.new(value)\n    made.one(5)"))
        .should contain("cannot reenter its allocating method")
      nested_refusal(scratch, "cross-class", source.sub("leaf = ::Leaf.new(value)\n    own = ::Cell.new(9)\n    leaf.pair(3)", "leaf = ::Leaf.new(value)\n    own = ::Cell.new(9)\n    node = ::Node.new(value)\n    node.deep(3)"))
        .should contain("cannot reenter its allocating method")
      nested_refusal(scratch, "projected", source.sub("first.next(0).read(100)", "first.next(0).work(100)"))
        .should contain("a method called on a linked object must compute its result from one field read")
      factory = "  def build(value : ::Int32) : ::Leaf\n    made = ::Leaf.new(value)\n    made\n  end\n\n  # Main and other"
      nested_refusal(scratch, "factory", source.sub("  # Main and other", factory).sub("leaf.pair(3)", "leaf.build(3)"))
        .should contain("the local allocation call requires an exact scalar method of the object's class")
    end
  end
end
