require "../support/native_instance_arc_product"

private alias MethodGraphProduct = AdamasV2::SpecSupport::ArcProduct
private METHOD_GRAPH_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"

# Each allocating method returns only an Int32. The reference edges and aliases
# remain local to that invocation, including when a branch chooses an edge.
private METHOD_GRAPHS = {
  "graphs"   => {"34\n11\n", 5},
  "paths"    => {"41\n11\n", 5},
  "choice"   => {"24\n11\n", 4},
  "branches" => {"24\n11\n", 6},
}

private def check_method_graph_ir(ir : String, locals : Int32, conditional : Bool) : Nil
  ir.should_not contain("@GC_")
  ir.should_not contain("@malloc(")
  ir.should_not contain("@free(")
  ir.should_not contain("@adamas_arc_")
  ir.should_not contain("@adamas_atomic_")
  ir.should_not contain("%result_root")
  # The main owner and every method-local Node have distinct stack origins.
  ir.scan(/%allocated_\d+ = alloca i8, i64 16, align 8/).size.should eq(1)
  allocations = ir.scan(/%value_\d+ = alloca i8, i64 16, align 8/).map(&.[0])
  allocations.size.should eq(locals)
  allocations.uniq.size.should eq(locals)
  ir.should contain("store ptr %argument, ptr %method_")
  ir.should contain("load ptr, ptr ")
  ir.should contain("call ptr @instance_method_")
  ir.should contain("icmp sgt i32") if conditional
end

describe "ProductCompiler stack placement for closed method graphs" do
  it "allows cross-class edges in main but keeps borrowed links in private temporaries on GC" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-link-boundary") do |scratch|
      manifest = MethodGraphProduct.arc_manifest(scratch, METHOD_GRAPH_PROFILE)
      {"field-flow" => false, "local-links" => true}.each do |name, collector|
        project = File.join(__DIR__, "fixtures", "instance-bridge-#{name}")
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should_not be_empty
        output = File.join(scratch, name)
        ir = MethodGraphProduct.arc_compile(project, output, manifest, "release",
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: collector,
          inspect_optimized: ->(optimized : String) {
            optimized.should_not contain("@GC_")
            optimized.should_not contain("@malloc(")
            nil
          })
        if collector
          ir.should contain("@GC_malloc(")
          ir.should contain("@instance_roots")
        else
          ir.should_not contain("@GC_")
          ir.should_not contain("@malloc(")
          ir.scan(/%allocated_\d+ = alloca i8,/).size.should eq(4)
          ir.scan(/%value_\d+ = alloca i8,/).size.should eq(1)
        end
        result = MethodGraphProduct.arc_run(output)
        result[:code].should eq(0), "#{name}: #{result[:stderr]}"
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty
      end
    end
  end

  it "preserves local cycles, paths and conditional links across optimization modes" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-graphs") do |scratch|
      manifest = MethodGraphProduct.arc_manifest(scratch, METHOD_GRAPH_PROFILE)
      METHOD_GRAPHS.each do |name, (expected, locals)|
        project = File.join(__DIR__, "fixtures", "instance-bridge-local-#{name}")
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
          check_method_graph_ir(ir, locals, name == "choice" || name == "branches")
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
