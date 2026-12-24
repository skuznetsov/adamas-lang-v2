require "../support/native_instance_arc_product"

private alias CallerGraphProduct = AdamasV2::SpecSupport::ArcProduct
private CALLER_GRAPH_PROFILE       = "bdwgc-8.2.12-hybrid-stack-v1"
private INDEPENDENT_FACTORY_GRAPH  = File.join(__DIR__, "fixtures", "instance-bridge-independent-factories")
private REPEATED_FACTORY_GRAPH     = File.join(__DIR__, "fixtures", "instance-bridge-repeated-choice")
private INDEPENDENT_FACTORY_OUTPUT = "17\n12\n75\n72\n15\n11\n11\n72\n13\n14\n11\n"
private REPEATED_FACTORY_OUTPUT    = "12\n72\n72\n13\n13\n73\n100\n"
private SELECTED_FACTORY           = File.join(__DIR__, "fixtures", "instance-bridge-selected-factory")
private SELECTED_FACTORY_OUTPUT    = "29\n29\n12\n72\n23\n13\n74\n"

private def check_no_caller_factory_heap(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots", "%result_root"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def check_caller_factory_graph_ir(
  ir : String,
  site_counts : Array(Int32),
  method_count : Int32,
  selected_site : Int32? = nil,
) : Nil
  check_no_caller_factory_heap(ir)
  calls = ir.lines.select { |line| line.includes?("call ptr @instance_method_") && line.includes?("%factory_result_") }
  calls.size.should eq(site_counts.size)
  call_slots = calls.map_with_index do |line, index|
    id = line.match(/%value_(\d+) = call ptr/).not_nil![1]
    slots = line.scan(/ptr (%factory_result_\d+(?:_\d+)?)/).map(&.[1])
    slots.should eq(Array.new(site_counts[index]) { |site| site == 0 ? "%factory_result_#{id}" : "%factory_result_#{id}_#{site}" })
    slots
  end
  all_slots = call_slots.flatten
  all_slots.uniq.size.should eq(all_slots.size)
  allocas = ir.scan(/^\s*(%factory_result_\d+(?:_\d+)?) = alloca i8, i64 \d+, align 8$/m).map(&.[1])
  allocas.sort.should eq(all_slots.sort)

  symbols = calls.map { |line| line.match(/@(instance_method_\d+)\(/).not_nil![1] }.uniq
  symbols.size.should eq(method_count)
  symbols.each do |symbol|
    start = ir.index("define internal ptr @#{symbol}(").not_nil!
    finish = ir.index("\n}", start).not_nil!
    definition = ir[start, finish - start].not_nil!
    returned = definition.match(/ret ptr (%[\w.]+)/).not_nil![1]
    if selected_site
      expected = selected_site == 0 ? "%result_storage" : "%result_storage_#{selected_site}"
      returned.should eq(expected)
    else
      definition.should contain("#{returned} = select i1")
    end
    definition.should_not contain("alloca i8") # returned objects live in caller storage
    parameters = definition.lines.first.scan(/ptr (%result_storage(?:_\d+)?)/).map(&.[1])
    call_index = calls.index { |line| line.includes?("@#{symbol}(") }.not_nil!
    parameters.size.should eq(call_slots[call_index].size)
  end
end

private def check_caller_factory_graph(
  fixture : String,
  expected : String,
  site_counts : Array(Int32),
  method_count : Int32,
  selected_site : Int32? = nil,
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("caller-factory-graph") do |scratch|
    manifest = CallerGraphProduct.arc_manifest(scratch, CALLER_GRAPH_PROFILE)
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq(expected)
    %w(debug release).each do |mode|
      inspect = ->(optimized : String) { check_no_caller_factory_heap(optimized) }
      output = File.join(scratch, mode)
      ir = CallerGraphProduct.arc_compile(fixture, output, manifest, mode,
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
        inspect_optimized: mode == "release" ? inspect : nil)
      check_caller_factory_graph_ir(ir, site_counts, method_count, selected_site)
      result = CallerGraphProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(oracle[:stdout])
      result[:stderr].should be_empty
    end
  end
end

describe "ProductCompiler multi-site caller-owned factory graphs" do
  it "keeps dynamic linked factory graphs in distinct caller-frame sites through wrapper choice and mutation" do
    check_caller_factory_graph(INDEPENDENT_FACTORY_GRAPH, INDEPENDENT_FACTORY_OUTPUT, [3, 3, 2, 2], 2)
  end

  it "returns each nested repeated-choice factory site through its caller-owned object storage" do
    check_caller_factory_graph(REPEATED_FACTORY_GRAPH, REPEATED_FACTORY_OUTPUT, [3, 3, 3], 1)
  end

  it "returns an unconditional later factory allocation from separate caller-owned sites" do
    check_caller_factory_graph(SELECTED_FACTORY, SELECTED_FACTORY_OUTPUT, [2, 2], 1, selected_site: 1)
  end

  it "preserves checked overflow in an unused multi-site factory result argument" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("caller-factory-graph-overflow") do |scratch|
      manifest = CallerGraphProduct.arc_manifest(scratch, CALLER_GRAPH_PROFILE)
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(INDEPENDENT_FACTORY_GRAPH, "main.cr"))
        .sub("factory = Holder.new(owner, 0)", "unused = owner.local(owner.read(0) + 2147483647)\nfactory = Holder.new(owner, 0)")
      source.should contain("unused = owner.local(owner.read(0) + 2147483647)")
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:exit_code].should_not eq(0)
      oracle[:stdout].should be_empty
      oracle[:stderr].should contain("OverflowError")

      %w(debug release).each do |mode|
        inspect = ->(optimized : String) do
          optimized.should contain("call void @llvm.trap(")
          check_no_caller_factory_heap(optimized)
        end
        output = File.join(scratch, mode)
        ir = CallerGraphProduct.arc_compile(project, output, manifest, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        ir.should contain("call { i32, i1 } @llvm.sadd.with.overflow.i32(")
        check_caller_factory_graph_ir(ir, [3, 3, 3, 2, 2], 2)
        result = CallerGraphProduct.arc_run(output)
        result[:signal].should eq(Signal::TRAP), result[:stderr]
        result[:stdout].should be_empty
      end
    end
  end
end
