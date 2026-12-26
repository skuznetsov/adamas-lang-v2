require "../support/native_instance_arc_product"

private alias FactoryGraphProduct = AdamasV2::SpecSupport::ArcProduct
private alias FactoryGraphBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias FactoryGraphMode = AdamasV2::NativeInstanceOptimizationMode
private FACTORY_GRAPH_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private FACTORY_GRAPH_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-factory-graphs")
private FACTORY_GRAPH_OUTPUT  = "21\n31\n7\n32\n3\n21\n32\n40\n50\n3\n50\n11\n12\n73\n73\n36\n36\n80\n14\n50\n"

# The fixture's classes with another main.
private def factory_graph_source(main : String) : String
  File.read(File.join(FACTORY_GRAPH_PROJECT, "main.cr")).split("\nseed = ", 2).first + "\n" + main
end

private def factory_graph_project(scratch : String, label : String, source : String) : String
  project = File.join(scratch, label)
  Dir.mkdir(project)
  File.write(File.join(project, "main.cr"), source)
  project
end

private def check_factory_graph_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def factory_graph_roots_manifest(scratch : String, policy : String) : String
  manifest = JSON.parse(File.read(FactoryGraphProduct.arc_manifest(scratch, "bdwgc-8.2.12-partial-graph-locals-v1")))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-#{policy}")
  path = File.join(scratch, "#{policy}.json")
  File.write(path, manifest.to_json)
  path
end

# Let the observer allocate and read the root table.
private def expose_factory_graph_roots(ir : String, visible : Int32? = nil) : String
  count = visible || ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1]
  ir.gsub("@GC_malloc(", "@adamas_spec_allocate(") + <<-LLVM

    define ptr @adamas_spec_root_slots() {
      ret ptr @instance_roots
    }

    define i64 @adamas_spec_root_count() {
      ret i64 #{count}
    }

    LLVM
end

describe "ProductCompiler graphs built by factories" do
  it "matches Crystal without a collector and sizes each object by its class" do
    FactoryGraphBridge.with_scratch("stack-factory-graphs") do |scratch|
      manifest = FactoryGraphProduct.arc_manifest(scratch, FACTORY_GRAPH_PROFILE)
      # Main never creates the holder class of the second program.
      private_holder = factory_graph_project(scratch, "holder", factory_graph_source(<<-CRYSTAL))
        seed = Leaf.new(50, 51)
        copied = seed.copy(20)
        puts(copied.add(1))
        CRYSTAL
      {
        {FACTORY_GRAPH_PROJECT, FACTORY_GRAPH_OUTPUT, {12 => 9, 16 => 11, 24 => 3}},
        {private_holder, "21\n", {12 => 2, 16 => 1}},
      }.each do |project, expected, sizes|
        oracle = FactoryGraphBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{File.basename(project)}-#{mode}")
          inspect = ->(optimized : String) { check_factory_graph_ir(optimized) }
          ir = FactoryGraphProduct.arc_compile(project, output, manifest, mode, FactoryGraphMode::ElideLocalOwnership,
            inspect_optimized: mode == "release" ? inspect : nil)
          check_factory_graph_ir(ir)
          methods, main = ir.split("define i32 @main() {", 2)
          methods.should_not contain("alloca i8")
          main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).tally.should eq(sizes)
          # A caller passes the objects in the order of their creation.
          main.scan(/%factory_result_0(?:_\d+)? = alloca i8, i64 (\d+)/).map(&.[1].to_i).should eq([12, 16])
          result = FactoryGraphProduct.arc_run(output)
          result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
          result[:stdout].should eq(expected)
          result[:stderr].should be_empty
        end
      end
    end
  end

  it "charges each object of a factory by its class at the exact frame limit" do
    FactoryGraphBridge.with_scratch("factory-graph-limit") do |scratch|
      manifest = FactoryGraphProduct.arc_manifest(scratch, FACTORY_GRAPH_PROFILE)
      # The three first objects take 16 + 16 + 24 bytes, and so do those of
      # each call to share: 5 * 56 + 238 * 16 = 4088. The exact sizes 12, 16
      # and 24 would wrongly admit one more leaf.
      {238 => false, 239 => true}.each do |leaves, collector|
        padding = (0...leaves).map { |i| "p#{i} = Leaf.new(1, 2)" }.join("\n")
        project = factory_graph_project(scratch, "limit-#{leaves}", factory_graph_source(<<-CRYSTAL))
          seed = Leaf.new(50, 51)
          root = Branch.new(5, seed)
          pair = Pair.new(root, seed)
          #{padding}
          first = pair.share(70)
          second = first.share(71)
          third = second.share(72)
          fourth = third.share(73)
          puts(fourth.left(0).leaf(0).read(0))
          CRYSTAL
        output = File.join(scratch, "out-#{leaves}")
        ir = FactoryGraphProduct.arc_compile(project, output, manifest, "debug", FactoryGraphMode::ElideLocalOwnership, collector: collector)
        ir.includes?("@GC_malloc(").should eq(collector)
        result = FactoryGraphProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq("73\n")
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    FactoryGraphBridge.with_scratch("collector-factory-graphs") do |scratch|
      physical = [12, 16, 12, 16, 12, 16, 12, 16, 12, 16, 16, 12, 16, 24, 12, 16, 24]
      # Only copy drops an object. The result does not hold it, so the last
      # profile needs no memory for it.
      partial = physical.dup.tap(&.delete_at(1))
      cases = [
        {"scanned-instance-v1", FactoryGraphMode::Direct, physical},
        {"scanned-instance-v1", FactoryGraphMode::EmptySchedule, physical},
        {"scanned-instance-v1", FactoryGraphMode::ForwardLocalFields, physical},
        {"scanned-instance-v1", FactoryGraphMode::ElideLocalStores, physical},
        {"scanned-instance-v1", FactoryGraphMode::ScalarReplaceLocalFields, physical},
        {"virtual-scalar-locals-v1", FactoryGraphMode::ScalarReplaceLocalFields, physical},
        {"virtual-graph-locals-v1", FactoryGraphMode::ScalarReplaceLocalFields, physical},
        {"partial-graph-locals-v1", FactoryGraphMode::ScalarReplaceLocalFields, partial},
      ]
      cases.each do |profile, optimization, sizes|
        manifest = FactoryGraphProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = FactoryGraphProduct.arc_compile(FACTORY_GRAPH_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).should eq(sizes), label
          result = FactoryGraphProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(FACTORY_GRAPH_OUTPUT), label
        end
      end
    end
  end

  it "keeps every object of a returned graph reachable from the root table alone" do
    # Each program reads an object that only the returned graph holds, or
    # one that lost its holder, after another allocation.
    programs = {
      {"held", "91\n70\n13\n92\n", <<-CRYSTAL},
        shared = pair.share(70)
        later = seed.copy(90)
        puts(later.read(1))
        puts(shared.left(0).leaf(0).read(0))
        puts(shared.left(0).tag(0))
        puts(later.read(2))
        CRYSTAL
      {"relinked", "3\n30\n91\n", <<-CRYSTAL},
        made = root.grow(30)
        child = made.leaf(0)
        puts(made.put(seed, 0))
        later = seed.copy(90)
        puts(child.read(0))
        puts(later.read(1))
        CRYSTAL
      {"dropped", "13\n70\n91\n", <<-CRYSTAL},
        shared = pair.share(70)
        inner = shared.left(0)
        later = seed.copy(90)
        puts(inner.tag(0))
        puts(inner.leaf(0).read(0))
        puts(later.read(1))
        CRYSTAL
      {"chosen", "40\n50\n91\n", <<-CRYSTAL},
        low = root.either(seed, 3)
        first = low.regrow(seed, 40)
        high = root.either(seed, 4)
        later = seed.copy(90)
        puts(first.leaf(0).read(0))
        puts(high.leaf(0).read(0))
        puts(later.read(1))
        CRYSTAL
    }
    FactoryGraphBridge.with_scratch("factory-graph-roots") do |scratch|
      observer = FactoryGraphBridge.compile_probe_host(scratch, File.join(__DIR__, "fixtures/instance-exact-roots.c"),
        FactoryGraphProduct::ARC_PRODUCT_MANIFEST)
      expose = ->(ir : String) { expose_factory_graph_roots(ir) }
      projects = [{FACTORY_GRAPH_PROJECT, FACTORY_GRAPH_OUTPUT}]
      programs.each do |label, expected, main|
        project = factory_graph_project(scratch, label, factory_graph_source(<<-CRYSTAL))
          seed = Leaf.new(50, 51)
          root = Branch.new(5, seed)
          pair = Pair.new(root, seed)
          #{main}
          CRYSTAL
        oracle = FactoryGraphBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        projects << {project, expected}
      end
      %w(publish-once-v2 graph-v5 branch-v6 offset-reuse-v16).each do |policy|
        manifest = factory_graph_roots_manifest(scratch, policy)
        projects.each do |project, expected|
          label = "#{policy}-#{File.basename(project)}"
          output = File.join(scratch, label)
          FactoryGraphProduct.arc_compile(project, output, manifest, "debug", FactoryGraphMode::ScalarReplaceLocalFields,
            transform: expose, observer: observer, collector: true)
          result = FactoryGraphProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(expected), label
          discarded = result[:stderr].match(/\Adiscarded (\d+) of \d+\n\z/).not_nil![1].to_i
          # The first policy never clears a root. The others must do so, or
          # this test could not detect a lost one.
          policy == "publish-once-v2" ? discarded.should(eq(0), label) : discarded.should(be > 0, label)
        end
      end

      # Hide every root but the first from the observer. The program is
      # unchanged, so only the lost objects can change its result.
      hide = ->(ir : String) { expose_factory_graph_roots(ir, 1) }
      output = File.join(scratch, "lost")
      FactoryGraphProduct.arc_compile(FACTORY_GRAPH_PROJECT, output, factory_graph_roots_manifest(scratch, "publish-once-v2"), "debug",
        FactoryGraphMode::ScalarReplaceLocalFields, transform: hide, observer: observer, collector: true)
      result = FactoryGraphProduct.arc_run(output)
      {result[:code], result[:stdout]}.should_not eq({0, FACTORY_GRAPH_OUTPUT})
    end
  end

  it "refuses a later object, a mistyped one and a result of another class" do
    source = File.read(File.join(FACTORY_GRAPH_PROJECT, "main.cr"))
    grow = "    leaf = ::Leaf.new(value, 1)\n    made = ::Branch.new(7, leaf)\n    made\n"
    source.should contain(grow)
    argument = "constructor argument requires the exact typed parameter, an earlier local object of its class, a decimal Int32 literal, or one +, &+ or &- of literals and Int32 parameters"
    unknown = "method allocation requires an exact constructor of a known class"
    result_class = "return an object of ::Branch, the method's result class"
    FactoryGraphBridge.with_scratch("factory-graph-refusal") do |scratch|
      manifest = FactoryGraphProduct.arc_manifest(scratch, FACTORY_GRAPH_PROFILE)
      {
        {"later", grow, "    made = ::Branch.new(7, leaf)\n    leaf = ::Leaf.new(value, 1)\n    made\n", argument},
        {"itself", grow, grow.sub("(7, leaf)", "(7, made)"), "made is read before initialization"},
        {"self", grow, grow.sub("(7, leaf)", "(7, self)"), argument},
        {"class", "::Pair.new(branch, leaf)", "::Pair.new(branch, branch)", argument},
        {"unknown", grow, grow.sub("::Leaf.new", "::Missing.new"), unknown},
        {"relative", grow, grow.sub("::Leaf.new", "Leaf.new"), unknown},
        {"return", grow, grow.sub("    made\n", "    leaf\n"), result_class},
        {"arm", "    else\n      first\n", "    else\n      leaf\n", result_class},
      }.each do |label, from, to, message|
        changed = source.sub(from, to)
        changed.should_not eq(source)
        project = factory_graph_project(scratch, label, changed)
        output = File.join(scratch, "#{label}-out")
        error = expect_raises(Exception, "ARC product compilation failed") do
          FactoryGraphProduct.arc_compile(project, output, manifest, "debug", FactoryGraphMode::ElideLocalOwnership)
        end
        error.message.not_nil!.should contain(message), label
        File.exists?(output).should be_false
      end
    end
  end
end
