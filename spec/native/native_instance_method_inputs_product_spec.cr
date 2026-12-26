require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias InputProduct = AdamasV2::SpecSupport::ArcProduct
private alias InputBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias InputMode = AdamasV2::NativeInstanceOptimizationMode
private METHOD_INPUT_PROJECT = File.join(__DIR__, "fixtures", "instance-method-inputs")
private METHOD_INPUT_OUTPUT  = "3\n60\n50\n60\n35\n45\n202\n201\n202\n201\n"
private METHOD_INPUT_BUILDS  = {
  {"hybrid-stack-v1", InputMode::ElideLocalOwnership},
  {"hybrid-arc-v1", InputMode::Direct},
  {"scanned-instance-v1", InputMode::Direct},
  {"scanned-instance-v1", InputMode::ElideLocalStores},
  {"scanned-instance-v1", InputMode::ScalarReplaceLocalFields},
  {"virtual-graph-locals-v1", InputMode::ScalarReplaceLocalFields},
  {"partial-graph-locals-v1", InputMode::ScalarReplaceLocalFields},
}

private def input_text : String
  File.read(File.join(METHOD_INPUT_PROJECT, "main.cr"))
end

private def with_input_project(source : String, & : String, String ->) : Nil
  InputBridge.with_scratch("method-inputs") do |scratch|
    project = File.join(scratch, "source")
    Dir.mkdir(project)
    File.write(File.join(project, "main.cr"), source)
    yield scratch, project
  end
end

# Runs one source in every build. Without output, each build must trap.
private def check_inputs(source : String, output : String?, modes = {"debug"}) : Nil
  with_input_project(source) do |scratch, project|
    oracle = InputBridge.run_pinned(project)
    oracle[:success].should eq(!output.nil?), oracle[:stderr]
    if output
      oracle[:stdout].should eq(output)
    else
      oracle[:stderr].should contain("Arithmetic overflow (OverflowError)")
    end
    METHOD_INPUT_BUILDS.each do |profile, optimization|
      modes.each do |mode|
        label = "#{mode}-#{profile}-#{optimization}"
        binary = File.join(scratch, label)
        InputProduct.arc_compile(project, binary, InputProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}"), mode, optimization,
          collector: profile != "hybrid-stack-v1", inspect_optimized: ->(optimized : String) { optimized.should_not contain("@GC_") })
        result = InputProduct.arc_run(binary)
        if output
          {result[:code], result[:stdout]}.should eq({0, output}), "#{label}: #{result[:signal]} #{result[:stderr]}"
        else
          result[:signal].should eq(Signal::TRAP), label
        end
      end
    end
  end
end

# Without a proof the schedule must not forward any read of the method.
private def check_schedule(source : String, expected : Hash(String, Bool)) : Nil
  InputBridge.with_scratch("method-inputs-facts") do |scratch|
    File.write(File.join(scratch, "main.cr"), source)
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "method-inputs-facts")
    path = InputProduct.arc_manifest(scratch, "bdwgc-8.2.12-virtual-graph-locals-v1")
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, AdamasV2::NativeInstanceRuntimeFacts.load(path))
    schedule = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, InputMode::ScalarReplaceLocalFields,
      max_escape_operations: 65536, max_field_operations: 65536)
    expected.each do |name, known|
      ir = plan.method_irs.find! { |entry| entry.method.name == name }
      schedule.scalarized?(ir).should eq(known), name
      ir.operations.any? { |operation| schedule.forwards.has_key?(operation) }.should be_false unless known
    end
  end
end

describe "ProductCompiler Int32 methods with references and Int32 values" do
  it "takes references and Int32 values in any number and order" do
    check_inputs(input_text, METHOD_INPUT_OUTPUT, {"debug", "release"})
  end

  it "keeps the reads through each parameter" do
    source = input_text
    {
      {"own.link(0).read(10)", "own.link(0).read(2147483647)"},
      {"inner.made(100, two, 200, outer)", "inner.made(2147483647, two, 200, outer)"},
      {"reader.many(1, 3, inner, 100,", "reader.many(1, 3, inner, 2147483647,"},
    }.each do |before, after|
      source.scan(before).size.should eq(1), before
      check_inputs(source.sub(before, after), nil)
    end
  end

  it "optimizes a method if each read has one known target" do
    check_schedule(input_text, {"alone" => true, "both" => true, "pick" => false, "made" => false, "many" => false})
  end

  it "keeps the values but gives up the proof after many independent choices" do
    # Each parameter has count + 1 ranges. The limit is 32 combinations.
    {4 => true, 5 => false}.each do |count, known|
      choices = (0...count).flat_map do |index|
        %w(first second).map do |name|
          "    #{name}_#{index} = ::Node.new(3, low)\n    if #{name} > #{index}\n      #{name}_#{index}.put(left, 0)\n" \
          "    else\n      #{name}_#{index}.put(right, 0)\n    end\n"
        end
      end
      source = input_text.sub("  # A factory keeps two", <<-CRYSTAL)
          def maze(first : ::Int32, other : ::Node, second : ::Int32) : ::Int32
            low = ::Leaf.new(1000)
            high = ::Leaf.new(2000)
            left = ::Node.new(1, low)
            right = ::Node.new(2, high)
            own = ::Node.new(4, low)
        #{choices.join}
            own.put(other, 0)
            own.link(0).read(first)
            first_0.link(0).read(second)
            second_#{count - 1}.link(0).leaf(0).read(first)
          end

          # A factory keeps two
        CRYSTAL
      # Only the last choice by the second parameter decides the result.
      last = count - 1
      source += { {0, last}, {last + 1, last}, {0, last + 1}, {last + 1, last + 1} }.map { |first, second| "puts(inner.maze(#{first}, outer, #{second}))\n" }.join
      check_inputs(source, METHOD_INPUT_OUTPUT + "2000\n#{2001 + last}\n1000\n#{1001 + last}\n")
      check_schedule(source, {"maze" => known})
    end
  end

  it "refuses other uses of these parameters" do
    source = input_text
    {
      # Without an object of its own.
      {"    own = ::Node.new(5, leaf)\n    own.leaf(0).read(1)\n", "    @n + 1\n", "must start with an object of its own"},
      # A store into an object of the caller.
      {"    own.put(right, 0)\n    own.link(0).read(20)", "    left.put(right, 0)\n    own.link(0).read(20)", "requires a fresh local receiver"},
      # A call from another method.
      {"    own.put(right, 0)\n    own.link(0).read(20)", "    own.alone(leaf)\n    own.link(0).read(20)", "the local allocation call requires a decimal Int32 literal"},
    }.each do |before, after, message|
      source.scan(before).size.should eq(1), before
      with_input_project(source.sub(before, after)) do |scratch, project|
        InputBridge.run_pinned(project)[:success].should be_true
        expect_raises(Exception, message) do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "method-inputs-refusal")
        end
      end
    end
  end
end
