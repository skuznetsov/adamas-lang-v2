require "../support/native_instance_program"
require "../support/toolchain_manifest"

private STACK_GRAPH_PROFILE       = "bdwgc-8.2.12-hybrid-stack-v1"
private STACK_GRAPH_ARC_PROFILE   = "bdwgc-8.2.12-hybrid-arc-v1"
private STACK_GRAPH_FOREIGN_CYCLE = File.expand_path("fixtures/instance-bridge-foreign-cycle", __DIR__)

private STACK_GRAPH_NODE = <<-CRYSTAL
  class StackGraphNode
    def initialize(@value : ::Int32)
      @link = self
    end

    def link(unused : ::Int32) : ::StackGraphNode
      @link
    end

    def read(delta : ::Int32) : ::Int32
      @value &+ delta
    end
  end
  CRYSTAL

private def with_stack_graph_emission(project : String, profile : String = STACK_GRAPH_PROFILE, & : NamedTuple(ir: String, requires_collector: Bool) ->) : Nil
  _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "stack-graph-emission")
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-graph-profile") do |scratch|
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    manifest["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new(profile)
    path = File.join(scratch, "toolchain-manifest.json")
    File.write(path, manifest.to_json)
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
    yield AdamasV2::LLVMNativeInstanceEmitter.emit_with_runtime(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership)
  end
end

private def with_stack_graph_source(source : String, & : String ->) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-graph-source") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    yield scratch
  end
end

private def expect_stack_graph(emitted : NamedTuple(ir: String, requires_collector: Bool)) : Nil
  emitted[:requires_collector].should be_false
  emitted[:ir].should contain("alloca i8,")
  emitted[:ir].should_not contain("@GC_malloc(")
  emitted[:ir].should_not contain("@malloc(")
end

private def expect_stack_graph_collector(emitted : NamedTuple(ir: String, requires_collector: Bool)) : Nil
  emitted[:requires_collector].should be_true
  emitted[:ir].should contain("call ptr @GC_malloc(")
  emitted[:ir].should_not contain("@adamas_arc_")
  emitted[:ir].should_not contain("@adamas_atomic_")
end

describe "bounded mutable main graph placement" do
  it "places a self-linked graph on the stack only under the stack profile" do
    source = STACK_GRAPH_NODE + <<-CRYSTAL

      node = StackGraphNode.new(11)
      linked = node.link(0)
      puts(linked.read(1))
      CRYSTAL
    with_stack_graph_source(source) do |project|
      with_stack_graph_emission(project) { |emitted| expect_stack_graph(emitted) }
      with_stack_graph_emission(project, STACK_GRAPH_ARC_PROFILE) { |emitted| expect_stack_graph_collector(emitted) }
    end
  end

  it "places direct and recursive reference mutations on the stack" do
    source = <<-CRYSTAL
      class StackGraphValue
        def initialize(@value : ::Int32)
        end

        def read(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      class StackGraphHolder
        def initialize(@item : ::StackGraphValue)
        end

        def replace(other : ::StackGraphValue, unused : ::Int32) : ::Int32
          @item = other
          17
        end

        def item(unused : ::Int32) : ::StackGraphValue
          @item
        end
      end

      first = StackGraphValue.new(11)
      second = StackGraphValue.new(37)
      holder = StackGraphHolder.new(first)
      puts(holder.replace(second, 0))
      saved = holder.item(0)
      puts(saved.read(1))
      CRYSTAL
    with_stack_graph_source(source) do |project|
      with_stack_graph_emission(project) { |emitted| expect_stack_graph(emitted) }
      with_stack_graph_emission(project, STACK_GRAPH_ARC_PROFILE) { |emitted| expect_stack_graph_collector(emitted) }
    end
    recursive = source.sub("    17\n", <<-CRYSTAL
          if unused > 0
            self.replace(other, unused &- 1)
          else
            17
          end

      CRYSTAL
    )
    recursive.should_not eq(source)
    with_stack_graph_source(recursive) do |project|
      with_stack_graph_emission(project) { |emitted| expect_stack_graph(emitted) }
      with_stack_graph_emission(project, STACK_GRAPH_ARC_PROFILE) { |emitted| expect_stack_graph_collector(emitted) }
    end
  end

  it "falls back to the collector when later allocations exceed the budget after a self link" do
    source = STACK_GRAPH_NODE + <<-CRYSTAL

      class StackGraphPadding
        def initialize(@first : ::Int32, @second : ::Int32)
        end
      end
      CRYSTAL
    source += "\nnode = StackGraphNode.new(11)\n"
    source += (0...256).map { |i| "padding#{i} = StackGraphPadding.new(1, 2)" }.join("\n")
    source += "\nlinked = node.link(0)\nputs(linked.read(1))\n"
    with_stack_graph_source(source) do |project|
      with_stack_graph_emission(project) { |emitted| expect_stack_graph_collector(emitted) }
    end
  end

  it "admits an unrelated self link while a worker borrows a scalar object" do
    source = STACK_GRAPH_NODE + <<-CRYSTAL

      class StackGraphWorker
        def initialize(@value : ::Int32)
        end

        def read(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      node = StackGraphNode.new(11)
      worker = StackGraphWorker.new(37)
      result = 0
      ::Thread.new { result = worker.read(1) }.join
      puts(result)
      puts(node.read(2))
      CRYSTAL
    with_stack_graph_source(source) do |project|
      with_stack_graph_emission(project) { |emitted| expect_stack_graph(emitted) }
      with_stack_graph_emission(project, STACK_GRAPH_ARC_PROFILE) { |emitted| expect_stack_graph_collector(emitted) }
    end
  end

  it "keeps the foreign cycle on the collector" do
    with_stack_graph_emission(STACK_GRAPH_FOREIGN_CYCLE) { |emitted| expect_stack_graph_collector(emitted) }
  end
end
