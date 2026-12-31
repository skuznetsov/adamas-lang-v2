require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias FactoryCallProduct = AdamasV2::SpecSupport::ArcProduct
private alias FactoryCallBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias FactoryCallMode = AdamasV2::NativeInstanceOptimizationMode
private FACTORY_CALL_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private FACTORY_CALL_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-factory-calls")
private FACTORY_CALL_OUTPUT  = "21\n30\n9\n41\n3\n11\n104\n105\n13\n64\n21\n50\n3\n71\n"
# The objects of each method, in the order of their creation.
private FACTORY_CALL_SITES = {
  "build" => [12], "churn" => [12, 12], "grow" => [12, 16], "deep" => [12, 16], "probe" => [12, 16, 24],
  "either" => [12, 16, 24, 12, 16, 24], "pick" => [12, 12],
}
private FACTORY_CALL_SCALARS = {"churn", "deep", "probe"}

# The fixture's classes with another main.
private def factory_call_source(main : String) : String
  File.read(File.join(FACTORY_CALL_PROJECT, "main.cr")).split("\nseed = ", 2).first + "\n" + main
end

private def factory_call_project(scratch : String, label : String, source : String) : String
  project = File.join(scratch, label)
  Dir.mkdir(project)
  File.write(File.join(project, "main.cr"), source)
  project
end

private def check_factory_call_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots", "%result_root"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def factory_call_roots_manifest(scratch : String, policy : String, profile : String = "scanned-instance-v1") : String
  manifest = JSON.parse(File.read(FactoryCallProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-#{policy}")
  path = File.join(scratch, "#{policy}-#{profile}.json")
  File.write(path, manifest.to_json)
  path
end

private def factory_call_root_count(ir : String) : Int32
  ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1].to_i
end

# Let the observer allocate and read the root table.
private def expose_factory_call_roots(ir : String) : String
  ir.gsub("@GC_malloc(", "@adamas_spec_allocate(") + <<-LLVM

    define ptr @adamas_spec_root_slots() {
      ret ptr @instance_roots
    }

    define i64 @adamas_spec_root_count() {
      ret i64 #{factory_call_root_count(ir)}
    }

    LLVM
end

private def with_factory_call_plan(source : String, policy : String? = nil, & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  FactoryCallBridge.with_scratch("factory-call-plan") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "factory-call-plan")
    manifest = policy ? factory_call_roots_manifest(scratch, policy) : FactoryCallProduct.arc_manifest(scratch, FACTORY_CALL_PROFILE)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(manifest))
  end
end

describe "ProductCompiler factories that call allocating methods" do
  it "matches Crystal without a collector" do
    FactoryCallBridge.with_scratch("stack-factory-calls") do |scratch|
      manifest = FactoryCallProduct.arc_manifest(scratch, FACTORY_CALL_PROFILE)
      oracle = FactoryCallBridge.run_pinned(FACTORY_CALL_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(FACTORY_CALL_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_factory_call_ir(optimized) }
        ir = FactoryCallProduct.arc_compile(FACTORY_CALL_PROJECT, output, manifest, mode, FactoryCallMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_factory_call_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        # Main keeps the objects of its factories. A scalar method keeps
        # its own, also when a factory calls it.
        main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).tally.should eq({12 => 11, 16 => 6, 24 => 5})
        methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).sort
          .should eq(FACTORY_CALL_SITES.select(*FACTORY_CALL_SCALARS).values.flatten.sort)
        result = FactoryCallProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(FACTORY_CALL_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "charges the path of a method that only a factory calls at the exact frame limit" do
    # Main holds 16 bytes for each leaf and each branch, and so it does for
    # the two objects of grow. deep and churn keep 32 bytes each.
    {248 => false, 249 => true}.each do |leaves, collector|
      padding = (0...leaves).map { |i| "p#{i} = Leaf.new(1, 2)" }.join("\n")
      source = factory_call_source(<<-CRYSTAL)
        seed = Leaf.new(50, 51)
        root = Branch.new(5, seed)
        #{padding}
        grown = root.grow(seed, 30)
        puts(grown.leaf(0).read(0))
        CRYSTAL
      with_factory_call_plan(source) do |plan|
        proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        if collector
          proof.should be_nil
        else
          frame = proof.as(AdamasV2::NativeInstanceMainFrame)
          frame.method_frame_bytes.should eq(64_u64)
          frame.bytes.should eq(4032_u64)
        end
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    FactoryCallBridge.with_scratch("collector-factory-calls") do |scratch|
      # A method that makes such a call keeps all of its objects.
      scalars = FACTORY_CALL_SITES.reject("churn", "pick").merge({"pick" => [12, 12]})
      graphs = scalars.reject("probe")
      cases = [
        {"scanned-instance-v1", FactoryCallMode::Direct, FACTORY_CALL_SITES},
        {"scanned-instance-v1", FactoryCallMode::EmptySchedule, FACTORY_CALL_SITES},
        {"scanned-instance-v1", FactoryCallMode::ForwardLocalFields, FACTORY_CALL_SITES},
        {"scanned-instance-v1", FactoryCallMode::ElideLocalStores, FACTORY_CALL_SITES},
        {"scanned-instance-v1", FactoryCallMode::ScalarReplaceLocalFields, FACTORY_CALL_SITES},
        {"virtual-scalar-locals-v1", FactoryCallMode::ScalarReplaceLocalFields, scalars},
        {"virtual-graph-locals-v1", FactoryCallMode::ScalarReplaceLocalFields, graphs},
        {"partial-graph-locals-v1", FactoryCallMode::ScalarReplaceLocalFields, graphs},
      ]
      cases.each do |profile, optimization, sites|
        manifest = FactoryCallProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = FactoryCallProduct.arc_compile(FACTORY_CALL_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).sort.should eq(sites.values.flatten.sort), label
          result = FactoryCallProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(FACTORY_CALL_OUTPUT), label
        end
      end
    end
  end

  it "keeps the factory's objects rooted through a collection in a callee" do
    FactoryCallBridge.with_scratch("factory-call-roots") do |scratch|
      observer = FactoryCallBridge.compile_probe_host(scratch, File.join(__DIR__, "fixtures/instance-exact-roots.c"),
        FactoryCallProduct::ARC_PRODUCT_MANIFEST)
      {
        {"store-reload-after-may-collect-v1", 38}, {"publish-once-v2", 38}, {"last-use-v3", 38}, {"reuse-v4", 31},
        {"graph-v5", 19}, {"factory-reuse-v8", 18}, {"component-reuse-v11", 18}, {"offset-reuse-v16", 18},
      }.each do |policy, slots|
        manifest = factory_call_roots_manifest(scratch, policy)
        %w(debug release).each do |mode|
          {false, true}.each do |overlap|
            next if overlap && (mode == "release" || policy != "publish-once-v2")
            label = "#{mode}-#{policy}-#{overlap}"
            expose = ->(ir : String) do
              factory_call_root_count(ir).should eq(slots), label
              if overlap
                # Let a callee overwrite the roots of the calling method.
                changed = ir.gsub(/(%nested_root_\d+ = getelementptr inbounds ptr, ptr %result_root, i64) \d+/, "\\1 0")
                changed.should_not eq(ir)
                ir = changed
              end
              expose_factory_call_roots(ir)
            end
            output = File.join(scratch, label)
            FactoryCallProduct.arc_compile(FACTORY_CALL_PROJECT, output, manifest, mode, FactoryCallMode::Direct,
              transform: expose, observer: observer, collector: true)
            result = FactoryCallProduct.arc_run(output)
            if overlap
              {result[:code], result[:stdout]}.should_not eq({0, FACTORY_CALL_OUTPUT})
            else
              result[:code].should eq(0), "#{label}: #{result[:stderr]}"
              result[:stdout].should eq(FACTORY_CALL_OUTPUT), label
            end
          end
        end
      end
    end
  end

  it "borrows released roots for the whole call or not at all" do
    # build needs one root for its own leaf and two for churn. An arm of
    # either drops three neighbours, and an arm of pick only one. The
    # object that pick returns is next to it, where churn would put a root.
    cases = {
      {"wide", "41\n5\n", 3, <<-CRYSTAL},
        root = Branch.new(5, seed)
        pair = Pair.new(root, seed)
        kept = pair.either(3)
        made = seed.build(40)
        puts(made.read(0))
        puts(kept.left(0).tag(-6))
        CRYSTAL
      {"narrow", "41\n204\n", 0, <<-CRYSTAL},
        kept = seed.pick(4)
        made = seed.build(40)
        puts(made.read(0))
        puts(kept.read(0))
        CRYSTAL
    }
    FactoryCallBridge.with_scratch("factory-call-loans") do |scratch|
      observer = FactoryCallBridge.compile_probe_host(scratch, File.join(__DIR__, "fixtures/instance-exact-roots.c"),
        FactoryCallProduct::ARC_PRODUCT_MANIFEST)
      cases.each do |label, expected, borrowed, main|
        project = factory_call_project(scratch, label, factory_call_source("seed = Leaf.new(50, 51)\n#{main}"))
        oracle = FactoryCallBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        counts = %w(dynamic-reuse-v7 factory-reuse-v8 chain-reuse-v9 component-reuse-v11 budget-reuse-v13 offset-reuse-v16).map do |policy|
          output = File.join(scratch, "#{label}-#{policy}")
          count = 0
          expose = ->(ir : String) do
            count = factory_call_root_count(ir)
            loans = ir.scan(/%borrowed_root_\d+ = phi ptr/).size
            loans.should eq(policy == "dynamic-reuse-v7" ? 0 : borrowed), "#{label}-#{policy}"
            expose_factory_call_roots(ir)
          end
          FactoryCallProduct.arc_compile(project, output, factory_call_roots_manifest(scratch, policy), "debug",
            FactoryCallMode::Direct, transform: expose, observer: observer, collector: true)
          result = FactoryCallProduct.arc_run(output)
          result[:code].should eq(0), "#{label}-#{policy}: #{result[:stderr]}"
          result[:stdout].should eq(expected), "#{label}-#{policy}"
          count
        end
        counts.should eq(borrowed == 0 ? [6] * 6 : [12] + [11] * 5), label
      end
    end
  end

  it "keeps the collector when a class that only the callee of a factory creates has a finalizer" do
    source = factory_call_source(<<-CRYSTAL)
      seed = Leaf.new(50, 51)
      root = Branch.new(5, seed)
      grown = root.grow(seed, 30)
      puts(grown.leaf(0).read(0))
      CRYSTAL
    finalizer = source.sub("class Pair\n", "class Pair\n  def finalize : ::Int32\n    1\n  end\n\n")
    finalizer.should_not eq(source)
    {source => false, finalizer => true}.each do |text, collector|
      with_factory_call_plan(text) do |plan|
        AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).nil?.should eq(collector)
      end
    end
  end

  it "counts a factory toward the depth limit" do
    ladder = ->(depth : Int32) do
      methods = (1..depth).map do |level|
        call = level == depth ? "read" : "step#{level + 1}"
        "  def step#{level}(value : ::Int32) : ::Int32\n    made = ::Node.new(value)\n    made.#{call}(1)\n  end\n"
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
        end

        node = Node.new(1)
        made = node.build(2)
        puts(made.read(3))
        CRYSTAL
    end
    with_factory_call_plan(ladder.call(63)) do |plan|
      plan.root_slot_count.should eq(65)
      frame = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceMainFrame)
      frame.method_frame_bytes.should eq((63 * 8).to_u64)
      frame.bytes.should eq(16_u64)
    end
    expect_raises(Exception, "allocating methods nest more than 64 calls deep") do
      with_factory_call_plan(ladder.call(64)) { }
    end
  end

  it "refuses an unbound factory result and a projected call" do
    source = File.read(File.join(FACTORY_CALL_PROJECT, "main.cr"))
    call = "    made.probe(11)\n"
    source.should contain(call)
    FactoryCallBridge.with_scratch("factory-call-refusal") do |scratch|
      {
        {"factory", "    leaf.build(11)\n", "the local allocation call requires an exact scalar method of the object's class"},
        {"itself", "    made.grow(leaf, 11)\n", "expected an exact local reference setter"},
        {"projected", "    made.leaf(0).churn(11)\n", "a method called on a linked object must compute its result from one field read"},
      }.each do |label, changed, message|
        project = factory_call_project(scratch, label, source.sub(call, changed))
        output = File.join(scratch, "#{label}-out")
        error = expect_raises(Exception, "ARC product compilation failed") do
          FactoryCallProduct.arc_compile(project, output, FactoryCallProduct.arc_manifest(scratch, FACTORY_CALL_PROFILE), "debug",
            FactoryCallMode::ElideLocalOwnership)
        end
        error.message.not_nil!.should contain(message), label
        File.exists?(output).should be_false
      end
    end
  end
end
