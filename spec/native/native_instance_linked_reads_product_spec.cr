require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias ReadProduct = AdamasV2::SpecSupport::ArcProduct
private alias ReadBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias ReadMode = AdamasV2::NativeInstanceOptimizationMode
private READ_PROJECT = File.join(__DIR__, "fixtures", "instance-linked-reads")
private READ_OUTPUT  = "105\n7\n9\n8\n9\n203\n5\n6\n34\n9\n2147483647\n1\n"
private READ_BUILDS  = {
  {"hybrid-stack-v1", ReadMode::ElideLocalOwnership},
  {"hybrid-arc-v1", ReadMode::Direct},
  {"scanned-instance-v1", ReadMode::Direct},
  {"scanned-instance-v1", ReadMode::ElideLocalStores},
  {"scanned-instance-v1", ReadMode::ScalarReplaceLocalFields},
  {"virtual-graph-locals-v1", ReadMode::ScalarReplaceLocalFields},
  {"partial-graph-locals-v1", ReadMode::ScalarReplaceLocalFields},
}

private def read_text : String
  File.read(File.join(READ_PROJECT, "main.cr"))
end

private def with_read_project(source : String, & : String, String ->) : Nil
  ReadBridge.with_scratch("linked-reads") do |scratch|
    project = File.join(scratch, "source")
    Dir.mkdir(project)
    File.write(File.join(project, "main.cr"), source)
    yield scratch, project
  end
end

# Runs one source in every build. Without output, each build must trap.
private def check_reads(source : String, output : String?, modes = {"debug"}) : Nil
  with_read_project(source) do |scratch, project|
    oracle = ReadBridge.run_pinned(project)
    oracle[:success].should eq(!output.nil?), oracle[:stderr]
    if output
      oracle[:stdout].should eq(output)
    else
      oracle[:stderr].should contain("Arithmetic overflow (OverflowError)")
    end
    READ_BUILDS.each do |profile, optimization|
      modes.each do |mode|
        label = "#{mode}-#{profile}-#{optimization}"
        binary = File.join(scratch, label)
        ReadProduct.arc_compile(project, binary, ReadProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}"), mode, optimization,
          collector: profile != "hybrid-stack-v1", inspect_optimized: ->(optimized : String) { optimized.should_not contain("@GC_") })
        result = ReadProduct.arc_run(binary)
        if output
          {result[:code], result[:stdout]}.should eq({0, output}), "#{label}: #{result[:signal]} #{result[:stderr]}"
        else
          result[:signal].should eq(Signal::TRAP), label
        end
      end
    end
  end
end

describe "ProductCompiler reads of links that a method did not set" do
  it "reads through factory results and parameters" do
    check_reads(read_text, READ_OUTPUT, {"debug", "release"})
  end

  it "sees each store to a shared node between two reads" do
    source = read_text
    {
      # The first read of `shared` finds the first leaf.
      {"inner.shared(5)", "inner.shared(2147483647)"},
      # The factory reads the old leaf, the parameter and the new leaf.
      {"inner.build(outer, 9)", "inner.build(outer, 2147483647)"},
      {"one = Leaf.new(1)", "one = Leaf.new(2147483647)"},
      {"made.link(0).leaf(0).read(0)", "made.link(0).leaf(0).read(1)"},
    }.each do |before, after|
      source.scan(before).size.should eq(1), before
      check_reads(source.sub(before, after), nil)
    end
  end

  it "reads the right link after many independent choices" do
    choices = (0...5).flat_map do |index|
      %w(first second).map do |name|
        "node = ::Node.new(3, low)\nif #{name} > #{index}\n  node.put(#{index == 4 ? "made" : "left"}, 0)\n" \
        "else\n  node.put(right, 0)\nend\n".gsub("node", "#{name}_#{index}")
      end
    end
    source = read_text.sub("  def neither(", <<-CRYSTAL)
        def many(first : ::Int32, second : ::Int32) : ::Int32
          low = ::Leaf.new(1000)
          high = ::Leaf.new(2000)
          left = ::Node.new(1, low)
          right = ::Node.new(2, high)
          made = left.wrap(left, high, 5)
      #{choices.join}
          first_0.link(0).link(0).leaf(0).read(0)
          second_4.link(0).link(0).leaf(0).read(first)
        end

        def neither(
      CRYSTAL
    # Only the last choice by the second parameter decides the result.
    source += { {0, 4}, {5, 4}, {0, 5}, {5, 5} }.map { |first, second| "puts(outer.many(#{first}, #{second}))\n" }.join
    check_reads(source, READ_OUTPUT + "2000\n2005\n1000\n1005\n")
  end

  it "leaves a method unoptimized if its own links do not show the target" do
    ReadBridge.with_scratch("linked-reads-facts") do |scratch|
      File.write(File.join(scratch, "main.cr"), read_text)
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "linked-reads-facts")
      path = ReadProduct.arc_manifest(scratch, "bdwgc-8.2.12-virtual-graph-locals-v1")
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
      schedule = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, ReadMode::ScalarReplaceLocalFields)
      {"near" => true, "beyond" => false, "either" => false, "neither" => false, "shared" => false, "around" => false}.each do |name, known|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        facts = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_operations: 4096)
        facts.size.should eq(ir.allocations.size)
        facts.all?(&.escape.no_escape?).should eq(known), name
        AdamasV2::ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 4096).coverage_gap.nil?.should eq(known), name
        schedule.scalarized?(ir).should eq(known), name
        ir.operations.any? { |operation| schedule.forwards.has_key?(operation) }.should be_false unless known
      end
    end
  end
end
