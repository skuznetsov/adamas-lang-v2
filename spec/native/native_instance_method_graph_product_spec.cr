require "../support/native_instance_arc_product"

private alias MethodGraphProduct = AdamasV2::SpecSupport::ArcProduct
private METHOD_GRAPH_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"

# Each allocating method returns only an Int32. The reference edges and aliases
# remain local to that invocation, including when a branch chooses an edge.
private METHOD_GRAPHS = {
  "graphs"      => {"34\n11\n", 5},
  "paths"       => {"41\n11\n", 5},
  "choice"      => {"24\n11\n", 4},
  "branches"    => {"24\n11\n", 6},
  "independent" => {"24\n35\n35\n46\n11\n", 7},
  "proof-order" => {"22\n32\n22\n32\n17\n62\n", 6},
}

private def check_method_graph_stack_ir(ir : String, objects16 : Int32, objects8 : Int32 = 0) : Nil
  check_method_graph_no_heap(ir)
  {16 => objects16, 8 => objects8}.each do |size, expected|
    allocations = ir.scan(/%[A-Za-z0-9_.]+ = alloca i8, i64 #{size}, align 8/).map(&.[0])
    allocations.size.should eq(expected)
    allocations.uniq.size.should eq(expected)
  end
end

private def check_method_graph_no_heap(ir : String) : Nil
  ir.should_not contain("@GC_")
  ir.should_not contain("@malloc(")
  ir.should_not contain("@free(")
  ir.should_not contain("@adamas_arc_")
  ir.should_not contain("@adamas_atomic_")
  ir.should_not contain("@instance_roots")
  ir.should_not contain("atomicrmw")
end

private def check_method_graph_ir(ir : String, locals : Int32, conditional : Bool) : Nil
  check_method_graph_stack_ir(ir, locals + 1)
  ir.should contain("store ptr %argument, ptr %method_")
  ir.should contain("load ptr, ptr ")
  ir.should contain("call ptr @instance_method_")
  ir.should contain("icmp sgt i32") if conditional
end

private def check_private_graph_product(project : String, scratch : String, label : String,
                                        manifest : String, expected : String, objects16 : Int32,
                                        objects8 : Int32) : Nil
  oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
  oracle[:success].should be_true, "#{label}: #{oracle[:stderr]}"
  oracle[:stdout].should eq(expected)
  %w(debug release).each do |mode|
    output = File.join(scratch, "#{label}-#{mode}")
    ir = MethodGraphProduct.arc_compile(project, output, manifest, mode,
      AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
      inspect_optimized: ->(optimized : String) { check_method_graph_no_heap(optimized) })
    check_method_graph_stack_ir(ir, objects16, objects8)
    result = MethodGraphProduct.arc_run(output)
    result[:code].should eq(0), "#{label} #{mode}: #{result[:stderr]}"
    result[:stdout].should eq(expected)
    result[:stderr].should be_empty
  end
end

describe "ProductCompiler stack placement for closed method graphs" do
  it "keeps cross-class main edges in stack-owned objects" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-main-links") do |scratch|
      manifest = MethodGraphProduct.arc_manifest(scratch, METHOD_GRAPH_PROFILE)
      project = File.join(__DIR__, "fixtures", "instance-bridge-field-flow")
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      output = File.join(scratch, "field-flow")
      ir = MethodGraphProduct.arc_compile(project, output, manifest, "release",
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
        inspect_optimized: ->(optimized : String) { check_method_graph_no_heap(optimized) })
      check_method_graph_stack_ir(ir, 2, 3)
      result = MethodGraphProduct.arc_run(output)
      result[:code].should eq(0), result[:stderr]
      result[:stdout].should eq(oracle[:stdout])
      result[:stderr].should be_empty
    end
  end

  it "keeps typed main children live through fresh private stack graphs" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-borrowed-links") do |scratch|
      manifest = MethodGraphProduct.arc_manifest(scratch, METHOD_GRAPH_PROFILE)
      fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-links")
      expected = "13\n-12\n38\n72\n39\n74\n"
      project = fixture
      check_private_graph_product(project, scratch, "local-links", manifest, expected, 6, 2)

      direct_output = File.join(scratch, "local-links-direct")
      direct_ir = MethodGraphProduct.arc_compile(project, direct_output, manifest, "release",
        AdamasV2::NativeInstanceOptimizationMode::Direct, collector: true)
      direct_ir.should contain("@GC_malloc(")
      direct_ir.should contain("@instance_roots")
      direct = MethodGraphProduct.arc_run(direct_output)
      direct[:code].should eq(0), direct[:stderr]
      direct[:stdout].should eq(expected)
      direct[:stderr].should be_empty
    end
  end

  it "borrows typed main references inside mixed private stack graphs" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-mixed-borrows") do |scratch|
      manifest = MethodGraphProduct.arc_manifest(scratch, METHOD_GRAPH_PROFILE)
      project = File.join(__DIR__, "fixtures", "instance-bridge-mixed-locals")
      expected = "10\n16\n"
      check_private_graph_product(project, scratch, "mixed-locals", manifest, expected, 6, 1)
    end
  end

  it "preserves local cycles, paths and conditional links across optimization modes" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-graphs") do |scratch|
      manifest = MethodGraphProduct.arc_manifest(scratch, METHOD_GRAPH_PROFILE)
      METHOD_GRAPHS.each do |name, (expected, locals)|
        fixture = name == "proof-order" ? "instance-bridge-proof-order" : "instance-bridge-local-#{name}"
        project = File.join(__DIR__, "fixtures", fixture)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, "#{name}: #{oracle[:stderr]}"
        oracle[:stdout].should eq(expected)
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{name}-#{mode}")
          inspect = ->(optimized : String) do
            optimized.should_not contain("@GC_")
            optimized.should_not contain("@malloc(")
            optimized.should_not contain("@free(")
            optimized.should_not contain("atomicrmw")
            nil
          end
          ir = MethodGraphProduct.arc_compile(project, output, manifest, mode,
            AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
            inspect_optimized: mode == "release" ? inspect : nil)
          check_method_graph_ir(ir, locals,
            name == "choice" || name == "branches" || name == "independent" || name == "proof-order")
          result = MethodGraphProduct.arc_run(output)
          result[:code].should eq(0), "#{name}: #{result[:stderr]}"
          result[:stdout].should eq(oracle[:stdout])
          result[:stderr].should be_empty
        end
      end
    end
  end

  it "takes the other edge when the scalar input changes" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-graph-alternates") do |scratch|
      manifest = MethodGraphProduct.arc_manifest(scratch, METHOD_GRAPH_PROFILE)
      {"choice" => {-10, "35\n11\n"}, "branches" => {11, "55\n11\n"}}.each do |name, (input, expected)|
        fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-#{name}", "main.cr")
        source = File.read(fixture)
        source.includes?("owner.local(10)").should be_true
        project = File.join(scratch, name)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub("owner.local(10)", "owner.local(#{input})"))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, "#{name}: #{oracle[:stderr]}"
        oracle[:stdout].should eq(expected)
        output = File.join(scratch, "#{name}-release")
        MethodGraphProduct.arc_compile(project, output, manifest, "release",
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          inspect_optimized: ->(optimized : String) {
            optimized.should_not contain("@GC_")
            optimized.should_not contain("@malloc(")
            optimized.should_not contain("@free(")
            optimized.should_not contain("atomicrmw")
            nil
          })
        result = MethodGraphProduct.arc_run(output)
        result[:code].should eq(0), "#{name}: #{result[:stderr]}"
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty
      end
    end
  end
end
