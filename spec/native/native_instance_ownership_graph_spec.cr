require "../support/native_instance_program"
require "../support/toolchain_manifest"

private def graph_program(source : String, name : String)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch(name) do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    return AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, name).last
  end
  raise "scratch did not yield a program"
end

private def with_graph_plan(program : AdamasV2::ProjectNativeInstanceProgram, profile = "bdwgc-8.2.12-hybrid-arc-v1", & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("ownership-graph-profile") do |scratch|
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    manifest["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new(profile)
    path = File.join(scratch, "toolchain-manifest.json")
    File.write(path, manifest.to_json)
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
end

private GRAPH_DEFINITIONS = <<-CRYSTAL
  class Payload
    def initialize(@value : ::Int32)
    end

    def read(delta : ::Int32) : ::Int32
      @value &+ delta
    end
  end

  class Holder
    def initialize(@first : ::Payload, @tag : ::Int32, @second : ::Payload)
    end

    def first(unused : ::Int32) : ::Payload
      @first
    end

    def second(unused : ::Int32) : ::Payload
      @second
    end
  end

  class Outer
    def initialize(@holder : ::Holder)
    end

    def holder(unused : ::Int32) : ::Holder
      @holder
    end
  end

  CRYSTAL

describe "hybrid immutable instance ownership graphs" do
  it "declines a finalizer before choosing either owned placement" do
    definitions = GRAPH_DEFINITIONS.sub("  def initialize", "  def finalize : ::Int32\n    0\n  end\n\n  def initialize")
    definitions.should_not eq(GRAPH_DEFINITIONS)
    program = graph_program(definitions + "a = Payload.new(11)\nputs(a.read(1))\n", "ownership-observer")
    %w(bdwgc-8.2.12-hybrid-arc-v1 bdwgc-8.2.12-hybrid-stack-v1).each do |profile|
      with_graph_plan(program, profile) do |plan|
        AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
        emitted = AdamasV2::LLVMNativeInstanceEmitter.emit_with_runtime(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership)
        emitted[:requires_collector].should be_true
        emitted[:ir].should contain("call ptr @GC_malloc(")
      end
    end
  end

  it "reserves later objects in entry but initializes them only after checked arithmetic" do
    program = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-stack-order")
      a = Payload.new(11)
      puts(a.read(1) + a.read(2))
      b = Payload.new(37)
      puts(b.read(3))
      CRYSTAL
    with_graph_plan(program, "bdwgc-8.2.12-hybrid-stack-v1") do |plan|
      main = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership).split("define i32 @main() {").last
      main.index!("%allocated_1 = alloca").should be < main.index!("%header_0 =")
      main.index!("%header_1 =").should be > main.index!("main_overflow_ok_0:")
    end
  end

  it "bounds stack placement by the sum of individually rounded construction sizes" do
    {false, true}.each do |extra|
      source = <<-CRYSTAL
        class Pair
          def initialize(@first : ::Int32, @second : ::Int32)
          end
        end

        class Payload
          def initialize(@value : ::Int32)
          end

          def read(delta : ::Int32) : ::Int32
            @value &+ delta
          end
        end

        class Crate
          def initialize(@child : ::Payload)
          end

          def child(unused : ::Int32) : ::Payload
            @child
          end
        end
        CRYSTAL
      source += "\n" + (0...254).map { |i| "pair#{i} = Pair.new(1, 2)" }.join("\n") + "\n"
      source += <<-CRYSTAL
        child = Payload.new(11)
        box = Crate.new(child)
        spare = Payload.new(37)
        CRYSTAL
      source += "\nextra = Payload.new(1)\n" if extra
      source += "\nsaved = box.child(0)\nputs(saved.read(1))\nputs(spare.read(2))\n"
      program = graph_program(source, "ownership-stack-bound-#{extra}")
      with_graph_plan(program, "bdwgc-8.2.12-hybrid-stack-v1") do |plan|
        # The first 254 objects occupy 12 bytes each, rounded to 16.
        # Payload, Crate and the spare payload contribute 8 + 16 + 8.
        proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true)
        if extra
          proof.should be_a(AdamasV2::NativeInstanceOwnership)
          emitted = AdamasV2::LLVMNativeInstanceEmitter.emit_with_runtime(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership)
          emitted[:requires_collector].should be_false
          emitted[:ir].scan(/call ptr @malloc\(/).size.should eq(258)
          emitted[:ir].should_not contain("alloca i8")
        else
          frame = proof.as(AdamasV2::NativeInstanceMainFrame)
          frame.bytes.should eq(4096_u64)
          objects = [] of Tuple(Int32, UInt64)
          frame.each_object { |id, bytes| objects << {id, bytes} }
          objects.map(&.[0]).should eq(program.constructions.map(&.logical_object_id))
          objects.map(&.[1]).should eq(Array.new(254, 12_u64) + [8_u64, 16_u64, 8_u64])
        end
      end
      unless extra
        with_graph_plan(program) do |plan|
          AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_a(AdamasV2::NativeInstanceOwnership)
        end
      end
    end
  end

  it "borrows a bounded graph through join and keeps larger graphs on the heap" do
    program = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-stack-joined")
      child = Payload.new(11)
      holder = Holder.new(child, 7, child)
      result = 0
      ::Thread.new { result = holder.first(0).read(1) }.join
      puts(result)
      CRYSTAL
    with_graph_plan(program, "bdwgc-8.2.12-hybrid-stack-v1") do |plan|
      AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).should be_a(AdamasV2::NativeInstanceMainFrame)
      emitted = AdamasV2::LLVMNativeInstanceEmitter.emit_with_runtime(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership)
      emitted[:requires_collector].should be_false
      emitted[:ir].should contain("call i32 @pthread_join(")
      emitted[:ir].should_not contain("@malloc(")
    end

    holders = (0...174).map { |id| "holder#{id} = Holder.new(child, 7, child)" }.join("\n")
    large = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-stack-joined-large")
      child = Payload.new(11)
      #{holders}
      result = 0
      ::Thread.new { result = holder173.first(0).read(1) }.join
      puts(result)
      CRYSTAL
    with_graph_plan(large, "bdwgc-8.2.12-hybrid-stack-v1") do |plan|
      proof = AdamasV2::NativeInstanceOwnership.for_emission(plan, elide: true).as(AdamasV2::NativeInstanceOwnership)
      proof.atomic?(large.constructions.last.logical_object_id).should be_true
      emitted = AdamasV2::LLVMNativeInstanceEmitter.emit_with_runtime(plan, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership)
      emitted[:requires_collector].should be_false
      emitted[:ir].should contain("call ptr @malloc(")
      emitted[:ir].should_not contain("alloca i8")
    end
  end

  it "tracks shared duplicate edges and a saved nested getter beyond both holders" do
    program = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-graph-shared")
      a = Payload.new(11)
      b = Payload.new(37)
      left = Holder.new(a, 3, a)
      right = Holder.new(b, 5, a)
      outer = Outer.new(left)
      inner = outer.holder(0)
      saved = inner.second(0)
      alias_saved = saved
      other = right.first(0)
      puts(other.read(1))
      puts(alias_saved.read(2))
      CRYSTAL
    with_graph_plan(program) do |plan|
      proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
      a, b, left, right, outer = program.constructions
      children = {} of Int32 => Array(Int32)
      program.constructions.each do |construction|
        ids = [] of Int32
        proof.each_child(construction.logical_object_id) { |id| ids << id }
        children[construction.logical_object_id] = ids
      end
      children[a.logical_object_id].should be_empty
      children[b.logical_object_id].should be_empty
      children[left.logical_object_id].should eq([a.logical_object_id, a.logical_object_id])
      children[right.logical_object_id].should eq([b.logical_object_id, a.logical_object_id])
      children[outer.logical_object_id].should eq([left.logical_object_id])

      calls = program.invocations
      nested = calls.find! { |call| call.method_ir.method.name == "holder" }
      saved = calls.find! { |call| call.method_ir.method.name == "second" }
      other = calls.find! { |call| call.method_ir.method.name == "first" }
      reads = calls.select { |call| call.method_ir.method.name == "read" }
      proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(nested.result_id)).should eq(left.logical_object_id)
      proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(saved.result_id)).should eq(a.logical_object_id)
      proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(other.result_id)).should eq(b.logical_object_id)
      drops = {} of Int32 => Tuple(Int32, Int32, Int32)
      program.instructions.each_with_index do |_, index|
        proof.each_drop(index) do |id, aliases|
          drops.has_key?(id).should be_false
          drops[id] = {index, id, aliases}
        end
      end
      drops.size.should eq(5)
      drops[outer.logical_object_id][0].should eq(program.instructions.index!(nested))
      drops[left.logical_object_id][0].should eq(program.instructions.index!(saved))
      drops[right.logical_object_id][0].should eq(program.instructions.index!(other))
      drops[b.logical_object_id][0].should eq(program.instructions.index!(reads[0]))
      drops[a.logical_object_id][0].should eq(program.instructions.index!(reads[1]))
    end
  end

  it "drops a dead parent before its transitive and repeated children at the same instruction" do
    program = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-graph-drop-order")
      child = Payload.new(11)
      holder = Holder.new(child, 7, child)
      outer = Outer.new(holder)
      unrelated = Payload.new(37)
      puts(unrelated.read(1))
      CRYSTAL
    with_graph_plan(program) do |plan|
      proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
      child, holder, outer, unrelated = program.constructions
      index = program.instructions.index!(outer)
      drops = [] of Tuple(Int32, Int32)
      proof.each_drop(index) { |id, aliases| drops << {id, aliases} }
      drops.should eq([{outer.logical_object_id, 0}, {holder.logical_object_id, 0}, {child.logical_object_id, 0}])
      unrelated_drops = [] of Int32
      program.instructions.size.times do |i|
        proof.each_drop(i) { |id, _| unrelated_drops << i if id == unrelated.logical_object_id }
      end
      unrelated_drops.size.should eq(1)
      unrelated_drops.first.should be > index
    end
  end

  it "publishes only the child returned by a main-thread getter" do
    program = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-graph-join-child")
      child = Payload.new(11)
      holder = Holder.new(child, 7, child)
      saved = holder.first(0)
      result = 0
      ::Thread.new { result = saved.read(1) }.join
      puts(result)
      CRYSTAL
    with_graph_plan(program) do |plan|
      proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
      child, holder = program.constructions
      getter = program.invocations.find! { |call| call.method_ir.method.name == "first" }
      joined = program.instructions.index!(&.is_a?(AdamasV2::ProjectNativeInstanceJoinedThreadInstruction))
      proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(getter.result_id)).should eq(child.logical_object_id)
      proof.atomic?(child.logical_object_id).should be_true
      proof.atomic?(holder.logical_object_id).should be_false
      drops = [] of Int32
      proof.each_drop(joined) { |id, _| drops << id }
      drops.should eq([child.logical_object_id])
    end
  end

  it "publishes the holder and keeps its repeated child until the join" do
    program = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-graph-join-holder")
      child = Payload.new(11)
      holder = Holder.new(child, 7, child)
      result = 0
      ::Thread.new { result = holder.first(0).read(1) }.join
      puts(result)
      CRYSTAL
    with_graph_plan(program) do |plan|
      proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
      child, holder = program.constructions
      joined = program.instructions.index!(&.is_a?(AdamasV2::ProjectNativeInstanceJoinedThreadInstruction))
      proof.atomic?(holder.logical_object_id).should be_true
      proof.atomic?(child.logical_object_id).should be_false
      drops = [] of Int32
      proof.each_drop(joined) { |id, _| drops << id }
      drops.should eq([holder.logical_object_id, child.logical_object_id])
    end
  end

  it "keeps main origins separate from worker SSA and preserves shared children used after join" do
    program = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-graph-join-shared")
      child = Payload.new(11)
      other = Payload.new(37)
      holder = Holder.new(child, 7, child)
      shared = Holder.new(other, 8, child)
      selected = shared.first(0)
      result = 0
      ::Thread.new { result = holder.first(0).read(1) }.join
      puts(result)
      saved = shared.second(0)
      puts(saved.read(2))
      puts(selected.read(3))
      CRYSTAL
    with_graph_plan(program) do |plan|
      proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
      child, other, holder, shared = program.constructions
      selected = program.invocations.find! { |call| call.method_ir.method.name == "first" }
      saved = program.invocations.find! { |call| call.method_ir.method.name == "second" }
      joined = program.instructions.index!(&.is_a?(AdamasV2::ProjectNativeInstanceJoinedThreadInstruction))
      worker = program.instructions[joined].as(AdamasV2::ProjectNativeInstanceJoinedThreadInstruction)
      selected.result_id.should eq(0)
      worker.getter_call.not_nil!.result_id.should eq(0)
      proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(selected.result_id)).should eq(other.logical_object_id)
      proof.origin(AdamasV2::ProjectNativeInstanceResultRef.new(saved.result_id)).should eq(child.logical_object_id)
      proof.atomic?(holder.logical_object_id).should be_true
      [child, other, shared].each { |construction| proof.atomic?(construction.logical_object_id).should be_false }
      drops = {} of Int32 => Int32
      program.instructions.size.times { |i| proof.each_drop(i) { |id, _| drops[id] = i } }
      drops[holder.logical_object_id].should eq(joined)
      drops[child.logical_object_id].should be > joined
      drops[shared.logical_object_id].should be > joined
      drops[other.logical_object_id].should be > joined
    end
  end

  it "keeps an unrelated graph local during scalar publication" do
    program = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-graph-join-unrelated")
      child = Payload.new(11)
      holder = Holder.new(child, 7, child)
      published = Payload.new(37)
      result = 0
      ::Thread.new { result = published.read(1) }.join
      puts(result)
      saved = holder.first(0)
      puts(saved.read(2))
      CRYSTAL
    with_graph_plan(program) do |plan|
      proof = AdamasV2::NativeInstanceOwnership.build(plan).not_nil!
      child, holder, published = program.constructions
      proof.atomic?(published.logical_object_id).should be_true
      proof.atomic?(child.logical_object_id).should be_false
      proof.atomic?(holder.logical_object_id).should be_false
    end
  end

  it "keeps a joined program with a self-linked graph on the collector" do
    program = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-graph-join-cycle")
      class Node
        def initialize(@value : ::Int32)
          @link = self
        end

        def read(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      node = Node.new(11)
      published = Payload.new(37)
      result = 0
      ::Thread.new { result = published.read(1) }.join
      puts(result)
      puts(node.read(2))
      CRYSTAL
    {"bdwgc-8.2.12-hybrid-arc-v1", "bdwgc-8.2.12-hybrid-stack-v1"}.each do |profile|
      with_graph_plan(program, profile) do |plan|
        AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
        emitted = AdamasV2::LLVMNativeInstanceEmitter.emit_with_runtime(plan)
        emitted[:requires_collector].should be_true
        emitted[:ir].should contain("call ptr @GC_malloc(")
      end
    end
  end

  it "rejects self-linked construction even when no mutation is called" do
    source = <<-CRYSTAL
      class Node
        def initialize(@value : ::Int32)
          @link = self
        end

        def read(delta : ::Int32) : ::Int32
          @value &+ delta
        end
      end

      node = Node.new(7)
      puts(node.read(1))
      CRYSTAL
    program = graph_program(source, "ownership-graph-self")
    with_graph_plan(program) do |plan|
      AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
    end
  end

  it "rejects a reference mutation method" do
    source = GRAPH_DEFINITIONS.sub("  def first(", <<-CRYSTAL) + <<-CRYSTAL
        def replace(other : ::Payload, unused : ::Int32) : ::Int32
          @first = other
          17
        end

        def first(
      CRYSTAL
      a = Payload.new(11)
      holder = Holder.new(a, 3, a)
      puts(holder.replace(a, 0))
      puts(a.read(1))
      CRYSTAL
    program = graph_program(source, "ownership-graph-mutation")
    with_graph_plan(program) do |plan|
      AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
    end
  end
end
