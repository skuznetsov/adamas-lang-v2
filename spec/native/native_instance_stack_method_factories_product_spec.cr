require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias MethodFactoryProduct = AdamasV2::SpecSupport::ArcProduct
private alias MethodFactoryBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias MethodFactoryMode = AdamasV2::NativeInstanceOptimizationMode
private METHOD_FACTORY_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private METHOD_FACTORY_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-method-factories")
private METHOD_FACTORY_OUTPUT  = "12\n12\n5\n206\n77\n40\n42\n2\n205\n94\n81\n82\n50\n209\n"
# The objects that each method creates, in order.
private METHOD_FACTORY_SITES = {
  "churn" => [12, 12], "build" => [12], "pick" => [12, 12], "trim" => [12, 16, 12], "first" => [12], "chain" => [12],
  "both" => [12], "join" => [12, 16, 24], "holds" => [12, 16, 24], "linked" => [12, 16, 24],
}
# The factories that each Int32 method calls.
private METHOD_FACTORY_CALLS = {
  "churn" => [] of String, "first" => ["build", "pick"], "chain" => ["build", "build", "pick"], "both" => ["trim"],
  "holds" => ["join", "join", "build"], "linked" => ["pick", "build"],
}

# The fixture's classes with another main.
private def method_factory_source(main : String) : String
  File.read(File.join(METHOD_FACTORY_PROJECT, "main.cr")).split("\nseed = ", 2).first + "\n" + main
end

private def check_method_factory_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots", "%result_root"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def method_factory_roots_manifest(scratch : String, policy : String, profile : String = "scanned-instance-v1") : String
  manifest = JSON.parse(File.read(MethodFactoryProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-#{policy}")
  path = File.join(scratch, "#{policy}-#{profile}.json")
  File.write(path, manifest.to_json)
  path
end

private def method_factory_root_count(ir : String) : Int32
  ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1].to_i
end

# Let the observer allocate and read the root table.
private def expose_method_factory_roots(ir : String) : String
  ir.gsub("@GC_malloc(", "@adamas_spec_allocate(") + <<-LLVM

    define ptr @adamas_spec_root_slots() {
      ret ptr @instance_roots
    }

    define i64 @adamas_spec_root_count() {
      ret i64 #{method_factory_root_count(ir)}
    }

    LLVM
end

private def with_method_factory_plan(source : String, & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  MethodFactoryBridge.with_scratch("method-factory-plan") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "method-factory-plan")
    manifest = MethodFactoryProduct.arc_manifest(scratch, METHOD_FACTORY_PROFILE)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(manifest))
  end
end

describe "ProductCompiler methods that call factories" do
  it "matches Crystal without a collector" do
    MethodFactoryBridge.with_scratch("stack-method-factories") do |scratch|
      manifest = MethodFactoryProduct.arc_manifest(scratch, METHOD_FACTORY_PROFILE)
      oracle = MethodFactoryBridge.run_pinned(METHOD_FACTORY_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(METHOD_FACTORY_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_method_factory_ir(optimized) }
        ir = MethodFactoryProduct.arc_compile(METHOD_FACTORY_PROJECT, output, manifest, mode, MethodFactoryMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_method_factory_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).tally.should eq({12 => 5, 16 => 2, 24 => 2})
        # A factory has no storage of its own. Its caller has it for each call.
        expected = METHOD_FACTORY_CALLS.flat_map do |name, factories|
          METHOD_FACTORY_SITES[name] + factories.flat_map { |factory| METHOD_FACTORY_SITES[factory] }
        end
        methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).sort.should eq(expected.sort)
        result = MethodFactoryProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(METHOD_FACTORY_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "charges the calling method for the objects of its factories at the exact frame limit" do
    # Main holds 16 bytes for each leaf. chain holds 16 for its own object and
    # 64 for its results, and churn 32 more below it.
    {248 => false, 249 => true}.each do |leaves, collector|
      padding = (0...leaves).map { |i| "p#{i} = Leaf.new(1, 2)" }.join("\n")
      with_method_factory_plan(method_factory_source("seed = Leaf.new(50, 51)\n#{padding}\nputs(seed.chain(3))\n")) do |plan|
        proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        if collector
          proof.should be_nil
        else
          frame = proof.as(AdamasV2::NativeInstanceMainFrame)
          frame.method_frame_bytes.should eq(112_u64)
          frame.bytes.should eq(3984_u64)
          # Main calls no factory, but the program has two.
          frame.factories?.should be_true
        end
      end
    end
  end

  it "charges a path that passes through a factory" do
    source = method_factory_source("seed = Leaf.new(50, 51)\nputs(seed.holds(seed, 32))\n")
    with_method_factory_plan(source) do |plan|
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      # 184 bytes in holds, 64 in first, which join calls, and 32 in churn.
      frame.method_frame_bytes.should eq(280_u64)
      frame.bytes.should eq(16_u64)
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    MethodFactoryBridge.with_scratch("collector-method-factories") do |scratch|
      # A method that calls a factory keeps all of its objects. A factory
      # can lose the objects before the one that it returns.
      scalars = METHOD_FACTORY_SITES.reject("churn")
      partial = scalars.merge({"trim" => [12]})
      cases = [
        {"scanned-instance-v1", MethodFactoryMode::Direct, METHOD_FACTORY_SITES},
        {"scanned-instance-v1", MethodFactoryMode::EmptySchedule, METHOD_FACTORY_SITES},
        {"scanned-instance-v1", MethodFactoryMode::ForwardLocalFields, METHOD_FACTORY_SITES},
        {"scanned-instance-v1", MethodFactoryMode::ElideLocalStores, METHOD_FACTORY_SITES},
        {"scanned-instance-v1", MethodFactoryMode::ScalarReplaceLocalFields, METHOD_FACTORY_SITES},
        {"virtual-scalar-locals-v1", MethodFactoryMode::ScalarReplaceLocalFields, scalars},
        {"virtual-graph-locals-v1", MethodFactoryMode::ScalarReplaceLocalFields, scalars},
        {"partial-graph-locals-v1", MethodFactoryMode::ScalarReplaceLocalFields, partial},
      ]
      cases.each do |profile, optimization, sites|
        manifest = MethodFactoryProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = MethodFactoryProduct.arc_compile(METHOD_FACTORY_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).sort.should eq(sites.values.flatten.sort), label
          result = MethodFactoryProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(METHOD_FACTORY_OUTPUT), label
        end
      end
    end
  end

  it "keeps a factory result rooted through a collection in a later call" do
    MethodFactoryBridge.with_scratch("method-factory-roots") do |scratch|
      observer = MethodFactoryBridge.compile_probe_host(scratch, File.join(__DIR__, "fixtures/instance-exact-roots.c"),
        MethodFactoryProduct::ARC_PRODUCT_MANIFEST)
      {
        "store-reload-after-may-collect-v1", "publish-once-v2", "last-use-v3", "reuse-v4", "graph-v5",
        "factory-reuse-v8", "component-reuse-v11", "offset-reuse-v16",
      }.each do |policy|
        manifest = method_factory_roots_manifest(scratch, policy)
        %w(debug release).each do |mode|
          {nil, "nested", "factory"}.each do |overlap|
            next if overlap && (mode == "release" || policy != "publish-once-v2")
            label = "#{mode}-#{policy}-#{overlap}"
            expose = ->(ir : String) do
              if overlap
                # Let a later call overwrite the roots of an earlier result.
                changed = ir.gsub(/(%#{overlap}_root_\d+ = getelementptr inbounds ptr, ptr %result_root, i64) \d+/, "\\1 1")
                changed.should_not eq(ir)
                ir = changed
              end
              expose_method_factory_roots(ir)
            end
            output = File.join(scratch, label)
            MethodFactoryProduct.arc_compile(METHOD_FACTORY_PROJECT, output, manifest, mode, MethodFactoryMode::Direct,
              transform: expose, observer: observer, collector: true)
            result = MethodFactoryProduct.arc_run(output)
            if overlap
              {result[:code], result[:stdout]}.should_not eq({0, METHOD_FACTORY_OUTPUT}), label
            else
              result[:code].should eq(0), "#{label}: #{result[:stderr]}"
              result[:stdout].should eq(METHOD_FACTORY_OUTPUT), label
            end
          end
        end
      end
    end
  end

  it "keeps the roots of each factory result before the shared range" do
    source = method_factory_source("seed = Leaf.new(50, 51)\nputs(seed.holds(seed, 32))\n")
    with_method_factory_plan(source) do |plan|
      methods = plan.method_irs.to_h { |ir| {ir.method.name, ir} }
      # The name, then its own objects, the start of the shared range and all slots.
      {"build" => {1, 1, 1}, "pick" => {2, 2, 2}, "churn" => {2, 2, 2}, "first" => {1, 4, 6}, "join" => {3, 3, 9}, "holds" => {3, 10, 15}}
        .each do |name, counts|
          ir = methods[name]
          {ir.allocation_count, ir.shared_root_offset, ir.root_slot_count}.should eq(counts), name
        end
      plan.root_slot_count.should eq(16)
    end
  end

  it "counts a factory toward the depth limit" do
    # The first method above top calls it directly before the long path. The
    # short path must not hide the depth behind the factory.
    ladder = ->(depth : Int32, above : Int32) do
      callers = (1..above).map do |level|
        call = level == above ? "made.top(1)" : "made.up#{level + 1}(1)"
        call = "made.top(3)\n    #{call}" if level == 1
        "  def up#{level}(value : ::Int32) : ::Int32\n    made = ::Node.new(value)\n    #{call}\n  end\n"
      end
      methods = (1..depth).map do |level|
        call = level == depth ? "made.read(1)" : "made.step#{level + 1}(1)"
        "  def step#{level}(value : ::Int32) : ::Int32\n    made = ::Node.new(value)\n    #{call}\n  end\n"
      end
      <<-CRYSTAL
        class Node
          def initialize(@value : ::Int32)
          end

          def read(delta : ::Int32) : ::Int32
            @value + delta
          end

        #{methods.join("\n")}
          def build(value : ::Int32) : ::Node
            made = ::Node.new(value)
            made.step1(2)
            made
          end

          def top(value : ::Int32) : ::Int32
            seed = ::Node.new(value)
            made = seed.build(3)
            made.read(1)
          end

        #{callers.join("\n")}
        end

        node = Node.new(1)
        puts(node.#{above == 0 ? "top" : "up1"}(2))
        CRYSTAL
    end
    { {62, 0}, {30, 32} }.each do |depth, above|
      with_method_factory_plan(ladder.call(depth, above)) do |plan|
        frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
        frame.method_frame_bytes.should eq((64 * 8).to_u64)
        plan.root_slot_count.should eq(65)
      end
      expect_raises(Exception, "allocating methods nest more than 64 calls deep") do
        with_method_factory_plan(above == 0 ? ladder.call(depth + 1, 0) : ladder.call(depth, above + 1)) { }
      end
    end
  end

  it "refuses other sources of a local object" do
    source = File.read(File.join(METHOD_FACTORY_PROJECT, "main.cr"))
    result = "a local can hold the result of a method that returns a new object of its own class"
    argument = "a factory argument requires a decimal Int32 literal, an Int32 parameter, one +, &+ or &- of them, or an object of the parameter's class"
    fresh = "bind a fresh local to an already constructed local or alias"
    MethodFactoryBridge.with_scratch("method-factory-refusal") do |scratch|
      manifest = MethodFactoryProduct.arc_manifest(scratch, METHOD_FACTORY_PROFILE)
      {
        {"scalar", "made = leaf.build(34)", "made = leaf.read(34)", result},
        {"getter", "made = leaf.build(34)", "made = twig.leaf(34)", result},
        {"unknown", "made = leaf.build(34)", "made = leaf.missing(34)", result},
        # The signature of a factory, but the result is not new.
        {"forwarded", "    made = seed.trim(value)\n    made.read(4)\n  end\n",
         "    made = seed.same(seed)\n    made.read(4)\n  end\n\n  def same(other : ::Leaf) : ::Leaf\n    other\n  end\n", result},
        {"receiver", "    made = seed.trim(value)\n    made.read(4)\n  end\n",
         "    made = seed.same(seed)\n    made.read(4)\n  end\n\n  def same(other : ::Leaf) : ::Leaf\n    self\n  end\n", result},
        {"own-field", "seed = Leaf.new(50, 51)\n", <<-CRYSTAL, result},
          class Node
            def initialize(@value : ::Int32)
              @link = self
            end

            def link(unused : ::Int32) : ::Node
              @link
            end

            def read(delta : ::Int32) : ::Int32
              @value + delta
            end

            def follow(value : ::Int32) : ::Int32
              made = ::Node.new(value)
              next_one = made.link(0)
              next_one.read(1)
            end
          end

          node = Node.new(1)
          puts(node.follow(2))
          seed = Leaf.new(50, 51)

          CRYSTAL
        {"arity", "made = leaf.build(34)", "made = leaf.build(34, 35)", result},
        {"parameter-receiver", "made = leaf.build(34)", "made = other.build(34)", fresh},
        {"self-receiver", "made = leaf.build(34)", "made = self.build(34)", fresh},
        {"rebind", "made = leaf.build(34)", "leaf = leaf.build(34)", fresh},
        {"computed", "leaf.build(34)", "leaf.build(34 * 1)", argument},
        {"reference-for-scalar", "leaf.build(34)", "leaf.build(other)", argument},
        {"scalar-for-reference", "seed.join(leaf, value)", "seed.join(1, value)", argument},
        {"wrong-class", "seed.join(leaf, value)", "seed.join(twig, value)", argument},
        {"terminal", "far.right(0).read(5)", "last = leaf.build(35)", "end the local allocation method with a scalar call"},
        # Only the callee knows what its result holds.
        {"unknown-link", "    far.turn(made, 0)\n", "", "getter must select a fresh local or a final typed reference parameter"},
        {"factory", "    inner.first(11)\n", "    extra = inner.build(11)\n", "a factory cannot call another factory"},
        {"reentry", "(value, 5)\n    made.add(1)\n", "(value, 5)\n    made.first(1)\n", "cannot reenter its allocating method"},
      }.each do |label, before, after, message|
        source.scan(before).size.should eq(1), label
        project = File.join(scratch, label)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub(before, after))
        output = File.join(scratch, "#{label}-out")
        error = expect_raises(Exception, "ARC product compilation failed") do
          MethodFactoryProduct.arc_compile(project, output, manifest, "debug", MethodFactoryMode::ElideLocalOwnership)
        end
        error.message.not_nil!.should contain(message), label
        File.exists?(output).should be_false
      end
    end
  end
end
