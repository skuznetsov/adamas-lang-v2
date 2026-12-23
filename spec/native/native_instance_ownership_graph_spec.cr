require "../support/native_instance_program"
require "../support/toolchain_manifest"

private def graph_program(source : String, name : String)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch(name) do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    return AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, name).last
  end
  raise "scratch did not yield a program"
end

private def with_graph_plan(program : AdamasV2::ProjectNativeInstanceProgram, & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("ownership-graph-profile") do |scratch|
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    manifest["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-hybrid-arc-v1")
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

  it "rejects a joined region when the program also owns reference fields" do
    program = graph_program(GRAPH_DEFINITIONS + <<-CRYSTAL, "ownership-graph-join")
      child = Payload.new(11)
      holder = Holder.new(child, 7, child)
      saved = holder.first(0)
      result = 0
      ::Thread.new { result = saved.read(1) }.join
      puts(result)
      CRYSTAL
    with_graph_plan(program) do |plan|
      AdamasV2::NativeInstanceOwnership.build(plan).should be_nil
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
