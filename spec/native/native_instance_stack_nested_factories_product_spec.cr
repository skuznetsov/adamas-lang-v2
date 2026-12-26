require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias NestedFactoryProduct = AdamasV2::SpecSupport::ArcProduct
private alias NestedFactoryBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias NestedFactoryMode = AdamasV2::NativeInstanceOptimizationMode
private NESTED_FACTORY_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private NESTED_FACTORY_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-nested-factories")
private NESTED_FACTORY_OUTPUT  = "167\n172\n94\n2\n50\n121\n5\n204\n124\n4\n50\n74\n7\n206\n77\n170\n"
# The objects that each method creates, in order.
private NESTED_FACTORY_OWN = {
  "churn" => [12, 12], "build" => [12], "pick" => [12, 12], "twice" => [12], "grow" => [12, 16],
  "join" => [12, 16, 24], "either" => [12, 16, 24, 24], "total" => [12, 16, 24],
}
# What a caller of each factory holds: the factory's objects, then those of
# the factories that it calls.
private NESTED_FACTORY_SITES = {
  "build"  => [12],
  "pick"   => [12, 12],
  "twice"  => [12, 12, 12, 12],
  "grow"   => [12, 16, 12, 12, 12],
  "join"   => [12, 16, 24, 12, 16, 12, 12, 12, 12, 12, 12, 12],
  "either" => [12, 16, 24, 24, 12, 16, 24, 12, 16, 12, 12, 12, 12, 12, 12, 12, 12, 12, 16, 12, 12, 12],
}
private NESTED_FACTORY_POLICIES = {
  "store-reload-after-may-collect-v1", "publish-once-v2", "last-use-v3", "reuse-v4", "graph-v5",
  "factory-reuse-v8", "component-reuse-v11", "offset-reuse-v16",
}

private def nested_factory_text : String
  File.read(File.join(NESTED_FACTORY_PROJECT, "main.cr"))
end

# The fixture's classes with another main.
private def nested_factory_source(main : String) : String
  nested_factory_text.split("\nseed = ", 2).first + "\n" + main
end

# A nested factory returns one of two objects. The setter changes the one that
# it chose, and then only this object holds the leaf.
private def selected_receiver_source : String
  source = nested_factory_text
  call = "    left = twig.grow(other, value)\n    right = inner.twice(value &+ 20)\n"
  source.scan(call).size.should eq(1)
  source.sub(call, "    left = twig.fork(other, value)\n    right = inner.twice(value &+ 20)\n    left.put(inner, 0)\n")
    .sub("  # The result holds an object that another factory chose", <<-CRYSTAL)
        def fork(other : ::Leaf, value : ::Int32) : ::Branch
          first = ::Branch.new(value, other)
          second = ::Branch.new(value, other)
          if value > 3
            second
          else
            first
          end
        end

        # The result holds an object that another factory chose
      CRYSTAL
end

# trim keeps only its last object in memory if the optimizer can remove objects.
private def trimming_factory_text : String
  nested_factory_text.sub("  # The caller cannot know", <<-CRYSTAL)
      def trim(value : ::Int32) : ::Leaf
        spare = ::Leaf.new(value, 13)
        holder = ::Branch.new(value, spare)
        spare.add(2)
        holder.leaf(0).read(1)
        made = ::Leaf.new(value, 14)
        made.add(3)
        made
      end

      # The caller cannot know
    CRYSTAL
end

# One class with more methods, and one object of it in main.
private def nested_factory_node(methods : String, main : String) : String
  <<-CRYSTAL
    class Node
      def initialize(@value : ::Int32)
      end

      def read(delta : ::Int32) : ::Int32
        @value + delta
      end

    #{methods}
    end

    node = Node.new(1)
    #{main}
    CRYSTAL
end

private def nested_factory_project(scratch : String, name : String, source : String) : String
  project = File.join(scratch, name)
  Dir.mkdir(project)
  File.write(File.join(project, "main.cr"), source)
  project
end

private def check_nested_factory_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots", "%result_root"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def nested_factory_allocas(ir : String) : Array(Int32)
  ir.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i)
end

private def nested_factory_roots_manifest(scratch : String, policy : String, profile : String = "scanned-instance-v1") : String
  manifest = JSON.parse(File.read(NestedFactoryProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-#{policy}")
  path = File.join(scratch, "#{policy}.json")
  File.write(path, manifest.to_json)
  path
end

# Let the observer allocate and read the root table.
private def expose_nested_factory_roots(ir : String) : String
  count = ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1]
  ir.gsub("@GC_malloc(", "@adamas_spec_allocate(") + <<-LLVM

    define ptr @adamas_spec_root_slots() {
      ret ptr @instance_roots
    }

    define i64 @adamas_spec_root_count() {
      ret i64 #{count}
    }

    LLVM
end

private def with_nested_factory_plan(source : String, *, policy : String? = nil, & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  NestedFactoryBridge.with_scratch("nested-factory-plan") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "nested-factory-plan")
    manifest = policy ? nested_factory_roots_manifest(scratch, policy) : NestedFactoryProduct.arc_manifest(scratch, NESTED_FACTORY_PROFILE)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(manifest))
  end
end

private def nested_factory_frame(plan : AdamasV2::ProjectNativeInstanceEmissionPlan) : AdamasV2::NativeInstanceMainFrame?
  AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame?)
end

# Run on the exact collector under every root policy.
private def check_nested_factory_roots(scratch : String, project : String, expected : String, *, overlaps : Bool, modes : Array(String) = %w(debug release)) : Nil
  observer = NestedFactoryBridge.compile_probe_host(scratch, File.join(__DIR__, "fixtures/instance-exact-roots.c"),
    NestedFactoryProduct::ARC_PRODUCT_MANIFEST)
  NESTED_FACTORY_POLICIES.each do |policy|
    manifest = nested_factory_roots_manifest(scratch, policy)
    modes.each do |mode|
      {nil, "nested", "factory"}.each do |overlap|
        next if overlap && (!overlaps || mode == "release" || policy != "publish-once-v2")
        label = "#{mode}-#{policy}-#{overlap}"
        expose = ->(ir : String) do
          if overlap
            # Let a later call overwrite the roots of an earlier result.
            changed = ir.gsub(/(%#{overlap}_root_\d+ = getelementptr inbounds ptr, ptr %result_root, i64) \d+/, "\\1 1")
            changed.should_not eq(ir)
            ir = changed
          end
          expose_nested_factory_roots(ir)
        end
        output = File.join(scratch, label)
        NestedFactoryProduct.arc_compile(project, output, manifest, mode, NestedFactoryMode::Direct,
          transform: expose, observer: observer, collector: true)
        result = NestedFactoryProduct.arc_run(output)
        if overlap
          {result[:code], result[:stdout]}.should_not eq({0, expected}), label
        else
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(expected), label
        end
      end
    end
  end
end

describe "ProductCompiler factories that call factories" do
  it "matches Crystal without a collector" do
    NestedFactoryBridge.with_scratch("stack-nested-factories") do |scratch|
      manifest = NestedFactoryProduct.arc_manifest(scratch, NESTED_FACTORY_PROFILE)
      oracle = NestedFactoryBridge.run_pinned(NESTED_FACTORY_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(NESTED_FACTORY_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_nested_factory_ir(optimized) }
        ir = NestedFactoryProduct.arc_compile(NESTED_FACTORY_PROJECT, output, manifest, mode, NestedFactoryMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_nested_factory_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        # Main and the two Int32 methods hold every object. No factory does.
        nested_factory_allocas(main).should eq([12, 16, 24] + NESTED_FACTORY_SITES.values_at("join", "join", "either", "either", "twice").flat_map(&.itself))
        held = methods.scan(/^define internal [^\n]*\{\n(.*?)^\}/m).map { |body| nested_factory_allocas(body[1]) }.reject(&.empty?)
        held.sort_by(&.size).should eq([NESTED_FACTORY_OWN["churn"], NESTED_FACTORY_OWN["total"] + NESTED_FACTORY_SITES["either"] + NESTED_FACTORY_SITES["twice"]])
        result = NestedFactoryProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(NESTED_FACTORY_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "needs no method that holds objects itself" do
    source = nested_factory_node(<<-METHODS, "near = node.again(20)\nfar = near.again(30)\nputs(near.read(1))\nputs(far.read(2))\n")
        def build(value : ::Int32) : ::Node
          made = ::Node.new(value)
          made
        end

        def again(value : ::Int32) : ::Node
          made = ::Node.new(value)
          one = made.build(value + 1)
          two = one.build(value + 2)
          two.read(3)
          made
        end
      METHODS
    NestedFactoryBridge.with_scratch("only-nested-factories") do |scratch|
      project = nested_factory_project(scratch, "project", source)
      manifest = NestedFactoryProduct.arc_manifest(scratch, NESTED_FACTORY_PROFILE)
      ir = NestedFactoryProduct.arc_compile(project, File.join(scratch, "out"), manifest, "debug", NestedFactoryMode::ElideLocalOwnership)
      check_nested_factory_ir(ir)
      methods, main = ir.split("define i32 @main() {", 2)
      nested_factory_allocas(methods).should be_empty
      nested_factory_allocas(main).should eq([8] * 7)
      result = NestedFactoryProduct.arc_run(File.join(scratch, "out"))
      {result[:code], result[:stdout], result[:stderr]}.should eq({0, "21\n32\n", ""})
    end
  end

  it "charges the caller for the objects of all levels at the exact frame limit" do
    # A leaf takes 16 bytes. either leaves 376 bytes to main, and join calls
    # twice, which calls churn with 32 bytes more.
    {227 => false, 228 => true}.each do |leaves, collector|
      padding = (0...leaves).map { |i| "p#{i} = Leaf.new(1, 2)" }.join("\n")
      main = "seed = Leaf.new(50, 51)\nroot = Branch.new(5, seed)\npair = Pair.new(root, seed)\n#{padding}\nlow = pair.either(seed, 3)\nputs(low.right(0).read(0))\n"
      with_nested_factory_plan(nested_factory_source(main)) do |plan|
        frame = nested_factory_frame(plan)
        if collector
          frame.should be_nil
        else
          frame = frame.not_nil!
          frame.method_frame_bytes.should eq(32_u64)
          frame.bytes.should eq(4064_u64)
          frame.factories?.should be_true
        end
      end
    end
    with_nested_factory_plan(nested_factory_source("seed = Leaf.new(50, 51)\nroot = Branch.new(5, seed)\npair = Pair.new(root, seed)\nputs(pair.total(seed, 2))\n")) do |plan|
      frame = nested_factory_frame(plan).not_nil!
      # total holds 56 bytes itself, 376 from either and 64 from twice.
      frame.method_frame_bytes.should eq(528_u64)
      frame.bytes.should eq(56_u64)
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    NestedFactoryBridge.with_scratch("collector-nested-factories") do |scratch|
      # A method that calls a factory keeps all of its objects. pick can lose
      # the object that it does not return only at run time, so it keeps both.
      scalars = NESTED_FACTORY_OWN.reject("churn")
      cases = [
        {"scanned-instance-v1", NestedFactoryMode::Direct, NESTED_FACTORY_OWN},
        {"scanned-instance-v1", NestedFactoryMode::EmptySchedule, NESTED_FACTORY_OWN},
        {"scanned-instance-v1", NestedFactoryMode::ForwardLocalFields, NESTED_FACTORY_OWN},
        {"scanned-instance-v1", NestedFactoryMode::ElideLocalStores, NESTED_FACTORY_OWN},
        {"scanned-instance-v1", NestedFactoryMode::ScalarReplaceLocalFields, NESTED_FACTORY_OWN},
        {"virtual-scalar-locals-v1", NestedFactoryMode::ScalarReplaceLocalFields, scalars},
        {"virtual-graph-locals-v1", NestedFactoryMode::ScalarReplaceLocalFields, scalars},
        {"partial-graph-locals-v1", NestedFactoryMode::ScalarReplaceLocalFields, scalars},
      ]
      cases.each do |profile, optimization, sites|
        manifest = NestedFactoryProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = NestedFactoryProduct.arc_compile(NESTED_FACTORY_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).sort.should eq(sites.values.flatten.sort), label
          result = NestedFactoryProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(NESTED_FACTORY_OUTPUT), label
        end
      end
    end
  end

  it "keeps the results of all levels rooted through collections in later calls" do
    NestedFactoryBridge.with_scratch("nested-factory-roots") do |scratch|
      check_nested_factory_roots(scratch, NESTED_FACTORY_PROJECT, NESTED_FACTORY_OUTPUT, overlaps: true)
    end
  end

  it "keeps the roots when a setter changes the object that a nested factory chose" do
    source = selected_receiver_source
    NestedFactoryBridge.with_scratch("nested-factory-choice-roots") do |scratch|
      project = nested_factory_project(scratch, "project", source)
      oracle = NestedFactoryBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should_not eq(NESTED_FACTORY_OUTPUT)
      check_nested_factory_roots(scratch, project, oracle[:stdout], overlaps: false, modes: %w(debug))
      output = File.join(scratch, "stack")
      ir = NestedFactoryProduct.arc_compile(project, output, NestedFactoryProduct.arc_manifest(scratch, NESTED_FACTORY_PROFILE), "debug",
        NestedFactoryMode::ElideLocalOwnership)
      check_nested_factory_ir(ir)
      result = NestedFactoryProduct.arc_run(output)
      {result[:code], result[:stdout], result[:stderr]}.should eq({0, oracle[:stdout], ""})
    end
    # The exact graph has no transfer for this store, so the coarser schedule
    # releases the slots.
    with_nested_factory_plan(source, policy: "graph-v5") do |plan|
      AdamasV2::NativeInstanceGraphLifetime.releases(plan).should be_nil
      AdamasV2::NativeInstanceRootLifetime.releases(plan).not_nil!.values.flatten.sort.should eq((0...plan.root_slot_count).to_a)
    end
  end

  it "replays the graph of every level and clears each root once" do
    with_nested_factory_plan(nested_factory_text, policy: "graph-v5") do |plan|
      releases = AdamasV2::NativeInstanceGraphLifetime.releases(plan).not_nil!
      releases.values.flatten.sort.should eq((0...plan.root_slot_count).to_a)
      # Nested bodies cost visits. Without them the coarser schedule applies.
      AdamasV2::NativeInstanceGraphLifetime.releases(plan, max_choice_visits: 0).should be_nil
    end
  end

  it "borrows released roots for all levels of a call or for none" do
    # Each arm of choose drops two neighbours, and one of the four is the
    # result of a nested call. again needs two roots, and more needs three.
    source = <<-CRYSTAL
      class Leaf
        def initialize(@n : ::Int32)
        end

        def read(delta : ::Int32) : ::Int32
          @n + delta
        end

        def build(value : ::Int32) : ::Leaf
          made = ::Leaf.new(value)
          made
        end

        def again(value : ::Int32) : ::Leaf
          made = ::Leaf.new(value)
          one = made.build(value + 1)
          one.read(2)
          made
        end

        def more(value : ::Int32) : ::Leaf
          made = ::Leaf.new(value)
          one = made.build(value + 1)
          two = one.build(value + 2)
          two.read(3)
          made
        end
      end

      class Pair
        def initialize(@left : ::Leaf, @right : ::Leaf)
        end

        def left(unused : ::Int32) : ::Leaf
          @left
        end

        def choose(value : ::Int32) : ::Pair
          low = ::Leaf.new(value)
          first = ::Pair.new(low, low)
          high = low.build(value + 10)
          second = ::Pair.new(high, high)
          if value > 3
            second
          else
            first
          end
        end
      end

      seed = Leaf.new(50)
      pair = Pair.new(seed, seed)
      CRYSTAL
    cases = {
      {"wide-first", "40\n4\n", 2, "kept = pair.choose(3)\nmade = seed.again(40)\n"},
      {"wide-second", "40\n16\n", 2, "kept = pair.choose(5)\nmade = seed.again(40)\n"},
      {"narrow", "40\n16\n", 0, "kept = pair.choose(5)\nmade = seed.more(40)\n"},
    }
    NestedFactoryBridge.with_scratch("nested-factory-loans") do |scratch|
      observer = NestedFactoryBridge.compile_probe_host(scratch, File.join(__DIR__, "fixtures/instance-exact-roots.c"),
        NestedFactoryProduct::ARC_PRODUCT_MANIFEST)
      cases.each do |label, expected, borrowed, main|
        project = nested_factory_project(scratch, label, "#{source}\n#{main}puts(made.read(0))\nputs(kept.left(0).read(1))\n")
        oracle = NestedFactoryBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        %w(dynamic-reuse-v7 factory-reuse-v8 offset-reuse-v16).each do |policy|
          output = File.join(scratch, "#{label}-#{policy}")
          loans = policy == "dynamic-reuse-v7" ? 0 : borrowed
          expose = ->(ir : String) do
            ir.scan(/%borrowed_root_\d+ = phi ptr/).size.should eq(loans), "#{label}-#{policy}"
            ir.should contain("@instance_roots = internal global [#{(borrowed == 0 ? 9 : 8) - loans} x ptr]")
            expose_nested_factory_roots(ir)
          end
          NestedFactoryProduct.arc_compile(project, output, nested_factory_roots_manifest(scratch, policy), "debug",
            NestedFactoryMode::Direct, transform: expose, observer: observer, collector: true)
          result = NestedFactoryProduct.arc_run(output)
          result[:code].should eq(0), "#{label}-#{policy}: #{result[:stderr]}"
          result[:stdout].should eq(expected), "#{label}-#{policy}"
        end
      end
    end
  end

  it "finds a nested result after the roots that the callee does not write" do
    source = trimming_factory_text
    source.scan(/= made\.build\(value \+ 1\)|= chosen\.build\(value \+ 10\)|= inner\.twice\(value &\+ 20\)|= seed\.build\(value \+ 30\)/).size.should eq(4)
    source = source.gsub(/\.build\((value \+ \d+)\)/, ".trim(\\1)").sub("inner.twice(value &+ 20)", "inner.trim(value &+ 20)")
    NestedFactoryBridge.with_scratch("nested-factory-partial") do |scratch|
      project = nested_factory_project(scratch, "project", source)
      oracle = NestedFactoryBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      observer = NestedFactoryBridge.compile_probe_host(scratch, File.join(__DIR__, "fixtures/instance-exact-roots.c"),
        NestedFactoryProduct::ARC_PRODUCT_MANIFEST)
      %w(publish-once-v2 graph-v5 offset-reuse-v16).each do |policy|
        manifest = nested_factory_roots_manifest(scratch, policy, "partial-graph-locals-v1")
        output = File.join(scratch, policy)
        expose = ->(ir : String) do
          trim = ir.scan(/^define internal [^\n]*\{\n(.*?)^\}/m).map(&.[1]).select(&.includes?("i32 14"))
          trim.size.should eq(1)
          trim[0].scan("@GC_malloc(").size.should eq(1)
          expose_nested_factory_roots(ir)
        end
        NestedFactoryProduct.arc_compile(project, output, manifest, "debug", NestedFactoryMode::ScalarReplaceLocalFields,
          transform: expose, observer: observer, collector: true)
        result = NestedFactoryProduct.arc_run(output)
        result[:code].should eq(0), "#{policy}: #{result[:stderr]}"
        result[:stdout].should eq(oracle[:stdout]), policy
      end
    end
  end

  it "keeps a nested result that main still holds after the link to it is gone" do
    template = trimming_factory_text.sub("  # The result holds an object that another factory chose", <<-CRYSTAL)
        def wrap(value : ::Int32) : ::Branch
          seed = ::Leaf.new(value, 15)
          inner = seed.trim(value)
          made = ::Branch.new(value, inner)
          made
        end

        # The result holds an object that another factory chose
      CRYSTAL
    template = template.split("\nseed = ", 2).first + <<-CRYSTAL

      seed = ::Leaf.new(1, 2)
      root = ::Branch.new(3, seed)
      wrapped = root.wrap(10)
      held = wrapped.leaf(0)
      puts(wrapped.put(seed, 0))
      extra = ::Leaf.new(99, 98)
      puts(held.read(0))
      puts(extra.read(0))
      CRYSTAL
    # The callee writes one root or two, and none for its two virtual objects.
    returned = "    made.add(3)\n    made\n"
    template.scan(returned).size.should eq(1)
    chosen = template.sub(returned, <<-CRYSTAL)
          made.add(3)
          other = ::Leaf.new(value, 16)
          if value > 3
            made
          else
            other
          end

      CRYSTAL
    # Main or another wrapper lowers the callee first, so the call in wrap names
    # a second IR of the method that the compiler emits once.
    wrapped = "wrapped = root.wrap(10)\n"
    template.scan(wrapped).size.should eq(1)
    direct = template.sub(wrapped, "early = seed.trim(5)\n" + wrapped)
    wrapper = template.match(/^  def wrap\(.*?^  end\n/m).not_nil![0]
    twice = template.sub(wrapper, wrapper + "\n" + wrapper.sub("def wrap(", "def rewrap("))
      .sub(wrapped, "early = root.rewrap(5)\n" + wrapped)
    observer_source = File.join(__DIR__, "fixtures/instance-exact-roots.c")
    NestedFactoryBridge.with_scratch("nested-factory-held") do |scratch|
      observer = NestedFactoryBridge.compile_probe_host(scratch, observer_source, NestedFactoryProduct::ARC_PRODUCT_MANIFEST)
      variants = {"one" => {template, 1}, "two" => {chosen, 2}, "direct" => {direct, 1}, "twice" => {twice, 1}}
      variants.each do |label, (source, physical)|
        project = nested_factory_project(scratch, label, source)
        oracle = NestedFactoryBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq("3\n13\n99\n")
        %w(publish-once-v2 graph-v5 factory-reuse-v8 offset-reuse-v16).each do |policy|
          manifest = nested_factory_roots_manifest(scratch, policy, "partial-graph-locals-v1")
          output = File.join(scratch, "#{label}-#{policy}")
          expose = ->(ir : String) do
            trim = ir.scan(/^define internal [^\n]*\{\n(.*?)^\}/m).map(&.[1]).select(&.includes?("i32 14"))
            trim.size.should eq(1)
            trim[0].scan("@GC_malloc(").size.should eq(physical)
            expose_nested_factory_roots(ir)
          end
          NestedFactoryProduct.arc_compile(project, output, manifest, "debug", NestedFactoryMode::ScalarReplaceLocalFields,
            transform: expose, observer: observer, collector: true)
          result = NestedFactoryProduct.arc_run(output)
          {result[:code], result[:stdout]}.should eq({0, oracle[:stdout]}), "#{label}-#{policy}: #{result}"
        end
      end
    end
  end

  it "keeps the roots of each nested result before the shared range" do
    with_nested_factory_plan(nested_factory_text) do |plan|
      methods = plan.method_irs.to_h { |ir| {ir.method.name, ir} }
      # The name, then its own objects, the start of the shared range and all slots.
      {
        "churn" => {2, 2, 2}, "build" => {1, 1, 1}, "pick" => {2, 2, 2}, "twice" => {1, 4, 6}, "grow" => {2, 5, 5},
        "join" => {3, 12, 14}, "either" => {4, 22, 22}, "total" => {3, 29, 31},
      }.each do |name, counts|
        ir = methods[name]
        {ir.allocation_count, ir.shared_root_offset, ir.root_slot_count}.should eq(counts), name
        ir.nested_factory_objects.should eq(counts[1] - counts[0])
        next unless sites = NESTED_FACTORY_SITES[name]?
        ir.shared_root_offset.should eq(sites.size)
      end
    end
  end

  it "counts nested factories toward the depth limit" do
    ladder = ->(depth : Int32) do
      methods = (1..depth).map do |level|
        call = level == depth ? "made.read(1)" : "next_one = made.step#{level + 1}(value + 1)"
        "  def step#{level}(value : ::Int32) : ::Node\n    made = ::Node.new(value)\n    #{call}\n    made\n  end\n"
      end
      nested_factory_node(methods.join("\n"), "made = node.step1(2)\nputs(made.read(1))\n")
    end
    with_nested_factory_plan(ladder.call(64)) do |plan|
      plan.root_slot_count.should eq(65)
      nested_factory_frame(plan).not_nil!.bytes.should eq((65 * 8).to_u64)
    end
    expect_raises(Exception, "allocating methods nest more than 64 calls deep") { with_nested_factory_plan(ladder.call(65)) { } }
  end

  it "bounds the objects of the factories called from a factory" do
    # wide leaves 64 objects, so full holds 16 times as many and one of its own.
    objects = (1..63).map { |i| "    p#{i} = ::Node.new(value)\n" }.join
    wide = "  def wide(value : ::Int32) : ::Node\n    made = ::Node.new(value)\n#{objects}    made\n  end\n"
    single = "  def single(value : ::Int32) : ::Node\n    made = ::Node.new(value)\n    made\n  end\n"
    calls = (1..16).map { |i| "    q#{i} = made.wide(#{i})\n" }.join
    full = ->(more : String) { "#{wide}\n#{single}\n  def full(value : ::Int32) : ::Node\n    made = ::Node.new(value)\n#{calls}#{more}    made\n  end\n" }
    main = "made = node.full(2)\nputs(made.read(1))\n"
    with_nested_factory_plan(nested_factory_node(full.call(""), main)) do |plan|
      plan.method_irs.find!(&.method.name.==("full")).nested_factory_objects.should eq(1024)
      plan.root_slot_count.should eq(1026)
      nested_factory_frame(plan).should be_nil
    end
    # Each level doubles the objects, far below the depth limit.
    doubled = (0..12).map do |level|
      nested = level == 12 ? "" : "    one = made.level#{level + 1}(1)\n    two = made.level#{level + 1}(2)\n"
      "  def level#{level}(value : ::Int32) : ::Node\n    made = ::Node.new(value)\n#{nested}    made\n  end\n"
    end
    [
      nested_factory_node(full.call("    last = made.single(17)\n"), main),
      nested_factory_node(doubled.join("\n"), "made = node.level0(2)\nputs(made.read(1))\n"),
    ].each do |source|
      expect_raises(Exception, "the factories called from a factory create more than 1024 objects") { with_nested_factory_plan(source) { } }
    end
  end

  it "refuses to return an object that another factory made" do
    source = nested_factory_text
    own = "return an object that the method constructs itself, not the result of another method"
    NestedFactoryBridge.with_scratch("nested-factory-refusal") do |scratch|
      manifest = NestedFactoryProduct.arc_manifest(scratch, NESTED_FACTORY_PROFILE)
      {
        {"result", "    made.add(100)\n    made\n", "    made.add(100)\n    one\n", own},
        {"alias", "    made.add(100)\n    made\n", "    made.add(100)\n    last = two\n    last\n", own},
        {"then-arm", "    if value > 3\n      second\n    else\n      first\n    end\n  end\n\n  def total", "    if value > 3\n      near\n    else\n      first\n    end\n  end\n\n  def total", own},
        {"else-arm", "      second\n    else\n      first\n    end\n  end\n\n  def total", "      second\n    else\n      near\n    end\n  end\n\n  def total", own},
        {"class", "    made.add(100)\n    made\n", "    made.add(100)\n    other = ::Branch.new(value, made)\n    other\n", "the method's result class"},
        {"direct", "    made.add(100)\n    made\n", "    made.add(100)\n    made.build(9)\n", "return the local bound by the construction assignment"},
        {"direct-loop", "one = made.build(value + 1)", "one = made.twice(value + 1)", "cannot reenter its allocating method"},
        {"loop", "    made = ::Leaf.new(value, 5)\n    made.add(1)\n", "    made = ::Leaf.new(value, 5)\n    more = made.twice(1)\n", "cannot reenter its allocating method"},
        {"unbound", "    late.add(7)\n", "    late.build(7)\n", "the local allocation call requires an exact scalar method of the object's class"},
        {"parameter-receiver", "late = chosen.build(value + 10)", "late = other.build(value + 10)", "bind a fresh local to an already constructed local or alias"},
      }.each do |label, before, after, message|
        source.scan(before).size.should eq(1), label
        project = nested_factory_project(scratch, label, source.sub(before, after))
        output = File.join(scratch, "#{label}-out")
        error = expect_raises(Exception, "ARC product compilation failed") do
          NestedFactoryProduct.arc_compile(project, output, manifest, "debug", NestedFactoryMode::ElideLocalOwnership)
        end
        error.message.not_nil!.should contain(message), label
        File.exists?(output).should be_false
      end
    end
  end
end
