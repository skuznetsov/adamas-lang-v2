require "../support/native_instance_arc_product"

private alias FactoryLinkProduct = AdamasV2::SpecSupport::ArcProduct
private alias FactoryLinkBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias FactoryLinkMode = AdamasV2::NativeInstanceOptimizationMode
private FACTORY_LINK_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private FACTORY_LINK_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-factory-links")
private FACTORY_LINK_OUTPUT  = "101\n105\n105\n8\n9\n30\n10\n30\n10\n3\n11\n3\n4\n202\n60\n67\n50\n67\n68\n203\n"

# The fixture's classes with another main.
private def factory_link_source(main : String) : String
  File.read(File.join(FACTORY_LINK_PROJECT, "main.cr")).split("\nowner = ", 2).first + "\n" + main
end

private def factory_link_project(scratch : String, label : String, source : String) : String
  project = File.join(scratch, label)
  Dir.mkdir(project)
  File.write(File.join(project, "main.cr"), source)
  project
end

private def check_factory_link_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def factory_link_roots_manifest(scratch : String, policy : String) : String
  manifest = JSON.parse(File.read(FactoryLinkProduct.arc_manifest(scratch, "bdwgc-8.2.12-partial-graph-locals-v1")))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-#{policy}")
  path = File.join(scratch, "#{policy}.json")
  File.write(path, manifest.to_json)
  path
end

# Let the observer allocate and read the root table.
private def expose_factory_link_roots(ir : String, visible : Int32? = nil) : String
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

describe "ProductCompiler links from factory results to caller objects" do
  it "matches Crystal without a collector" do
    FactoryLinkBridge.with_scratch("stack-factory-links") do |scratch|
      manifest = FactoryLinkProduct.arc_manifest(scratch, FACTORY_LINK_PROFILE)
      oracle = FactoryLinkBridge.run_pinned(FACTORY_LINK_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(FACTORY_LINK_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_factory_link_ir(optimized) }
        ir = FactoryLinkProduct.arc_compile(FACTORY_LINK_PROJECT, output, manifest, mode, FactoryLinkMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_factory_link_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        # Main owns every object, including the 22 that the factories make.
        methods.should_not contain("alloca i8")
        main.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i).tally.should eq({16 => 26, 12 => 2})
        main.scan(/%factory_result_\d+(?:_\d+)? = alloca/).size.should eq(22)
        # attach, wrap and either make one object, so its address is known.
        methods.scan(/define internal void @\w+\(.*ptr %result_storage\)/).size.should eq(3)
        methods.scan(/define internal ptr @\w+\(.*ptr %result_storage, ptr %result_storage_1\)/).size.should eq(5)
        result = FactoryLinkProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(FACTORY_LINK_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    FactoryLinkBridge.with_scratch("collector-factory-links") do |scratch|
      cases = [
        {"scanned-instance-v1", FactoryLinkMode::Direct},
        {"scanned-instance-v1", FactoryLinkMode::EmptySchedule},
        {"scanned-instance-v1", FactoryLinkMode::ForwardLocalFields},
        {"scanned-instance-v1", FactoryLinkMode::ElideLocalStores},
        {"scanned-instance-v1", FactoryLinkMode::ScalarReplaceLocalFields},
        {"virtual-scalar-locals-v1", FactoryLinkMode::ScalarReplaceLocalFields},
        {"virtual-graph-locals-v1", FactoryLinkMode::ScalarReplaceLocalFields},
        {"partial-graph-locals-v1", FactoryLinkMode::ScalarReplaceLocalFields},
      ]
      cases.each do |profile, optimization|
        manifest = FactoryLinkProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = FactoryLinkProduct.arc_compile(FACTORY_LINK_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          # A link to a caller object keeps the graph physical.
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).should eq([16] * 13), label
          result = FactoryLinkProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(FACTORY_LINK_OUTPUT), label
        end
      end
    end
  end

  it "keeps every linked object reachable from the root table alone" do
    # saved can name either result of choose or the peer in pick. Its last
    # physical link disappears before the next allocation. The same holds
    # for kept, which attach linked directly.
    saved = ->(first : Int32, second : Int32) do
      factory_link_source(<<-CRYSTAL)
        owner = Node.new(1)
        base = Node.new(100)
        mid = owner.choose(base, #{first})
        made = owner.pick(mid, #{second})
        saved = made.next_node(0)
        puts(made.link(made, 0))
        later = Node.new(90)
        puts(saved.read(1))
        puts(saved.next_node(0).read(2))
        last = owner.attach(later, 70)
        kept = last.next_node(0)
        puts(last.link(last, 0))
        final = Node.new(110)
        puts(kept.read(3))
        puts(final.read(0))
        CRYSTAL
    end
    FactoryLinkBridge.with_scratch("factory-link-roots") do |scratch|
      observer = FactoryLinkBridge.compile_probe_host(scratch, File.join(__DIR__, "fixtures/instance-exact-roots.c"),
        FactoryLinkProduct::ARC_PRODUCT_MANIFEST)
      expose = ->(ir : String) { expose_factory_link_roots(ir) }
      projects = [{FACTORY_LINK_PROJECT, FACTORY_LINK_OUTPUT}]
      { {3, 3, "4\n10\n11\n4\n93\n110\n"}, {3, 4, "4\n4\n102\n4\n93\n110\n"}, {4, 3, "4\n10\n11\n4\n93\n110\n"}, {4, 4, "4\n12\n102\n4\n93\n110\n"} }.each do |first, second, expected|
        project = factory_link_project(scratch, "saved-#{first}-#{second}", saved.call(first, second))
        oracle = FactoryLinkBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        projects << {project, expected}
      end
      %w(publish-once-v2 graph-v5 branch-v6 offset-reuse-v16).each do |policy|
        manifest = factory_link_roots_manifest(scratch, policy)
        projects.each do |project, expected|
          label = "#{policy}-#{File.basename(project)}"
          output = File.join(scratch, label)
          FactoryLinkProduct.arc_compile(project, output, manifest, "debug", FactoryLinkMode::ScalarReplaceLocalFields,
            transform: expose, observer: observer, collector: true)
          result = FactoryLinkProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(expected), label
          discarded = result[:stderr].match(/\Adiscarded (\d+) of \d+\n\z/).not_nil![1].to_i
          # The first policy never clears a root. The others must do so, or
          # this test could not detect a lost one.
          policy == "publish-once-v2" ? discarded.should(eq(0), label) : discarded.should(be > 0, label)
        end
      end

      # Hide every root but the owner's from the observer. The program is
      # unchanged, so only the lost objects can change its result.
      hide = ->(ir : String) { expose_factory_link_roots(ir, 1) }
      output = File.join(scratch, "lost")
      FactoryLinkProduct.arc_compile(FACTORY_LINK_PROJECT, output, factory_link_roots_manifest(scratch, "publish-once-v2"), "debug",
        FactoryLinkMode::ScalarReplaceLocalFields, transform: hide, observer: observer, collector: true)
      result = FactoryLinkProduct.arc_run(output)
      {result[:code], result[:stdout]}.should_not eq({0, FACTORY_LINK_OUTPUT})
    end
  end

  it "refuses every other use of a parameter in a factory" do
    source = File.read(File.join(FACTORY_LINK_PROJECT, "main.cr"))
    attach = "    item.link(other, 0)\n    item\n"
    source.should contain(attach)
    arms = "    if value > 3\n      item.link(other, 0)\n    else\n      item.link(peer, 0)\n    end\n"
    source.should contain(arms)
    receiver = "reference store requires a fresh local receiver and a fresh local object or a reference parameter"
    FactoryLinkBridge.with_scratch("factory-link-refusal") do |scratch|
      manifest = FactoryLinkProduct.arc_manifest(scratch, FACTORY_LINK_PROFILE)
      {
        {"receiver", attach, "    other.link(item, 0)\n    item\n", receiver},
        {"self", attach, "    item.link(self, 0)\n    item\n", receiver},
        {"scalar", attach, "    item.link(value, 0)\n    item\n", receiver},
        {"class", "    made.put(second, 0)\n    made\n", "    made.put(made, 0)\n    made\n", "requires an object of its parameter's class"},
        {"return", attach, "    item.link(other, 0)\n    other\n", "return the local bound by the construction assignment"},
        {"arm-receiver", arms, arms.sub("item.link(other, 0)", "other.link(item, 0)"), receiver},
        {"arm-self", arms, arms.sub("item.link(other, 0)", "item.link(self, 0)"), receiver},
        {"arm-return", "      second\n    else\n      first\n", "      other\n    else\n      first\n", "return choice must use an exact constructed local reference"},
      }.each do |label, from, to, message|
        changed = source.sub(from, to)
        changed.should_not eq(source)
        project = factory_link_project(scratch, label, changed)
        output = File.join(scratch, "#{label}-out")
        error = expect_raises(Exception, "ARC product compilation failed") do
          FactoryLinkProduct.arc_compile(project, output, manifest, "debug", FactoryLinkMode::ElideLocalOwnership)
        end
        error.message.not_nil!.should contain(message), label
        File.exists?(output).should be_false
      end
    end
  end
end
