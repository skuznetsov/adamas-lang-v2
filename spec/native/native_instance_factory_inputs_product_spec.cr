require "../support/native_instance_arc_product"
require "../support/native_instance_program"

private alias InputProduct = AdamasV2::SpecSupport::ArcProduct
private alias InputBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias InputMode = AdamasV2::NativeInstanceOptimizationMode
private INPUT_PROJECT = File.join(__DIR__, "fixtures", "instance-factory-inputs")
private INPUT_OUTPUT  = "1\n11\n5\n21\n3\n2147483647\n4\n42\n0\n52\n"
private INPUT_BUILDS  = {
  {"hybrid-stack-v1", InputMode::ElideLocalOwnership},
  {"scanned-instance-v1", InputMode::Direct},
  {"scanned-instance-v1", InputMode::ScalarReplaceLocalFields},
  {"virtual-graph-locals-v1", InputMode::ScalarReplaceLocalFields},
  {"partial-graph-locals-v1", InputMode::ScalarReplaceLocalFields},
}

private def input_text : String
  File.read(File.join(INPUT_PROJECT, "main.cr"))
end

private def input_compile(scratch : String, project : String, output : String, profile : String, optimization : InputMode, mode : String) : String
  manifest = InputProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
  InputProduct.arc_compile(project, output, manifest, mode, optimization, collector: profile != "hybrid-stack-v1",
    inspect_optimized: ->(optimized : String) { optimized.should_not contain("@GC_") })
end

private def with_input_project(source : String, & : String, String ->) : Nil
  InputBridge.with_scratch("factory-inputs") do |scratch|
    project = File.join(scratch, "source")
    Dir.mkdir(project)
    File.write(File.join(project, "main.cr"), source)
    yield scratch, project
  end
end

private def input_node_source(body : String) : String
  <<-CRYSTAL
    class Node
      def initialize(@n : ::Int32)
        @link = self
      end

      def read(delta : ::Int32) : ::Int32
        @n + delta
      end

      def link(unused : ::Int32) : ::Node
        @link
      end

      def put(other : ::Node, unused : ::Int32) : ::Int32
        @link = other
        1
      end

      def make(other : ::Node, first : ::Int32, second : ::Int32) : ::Node
    #{body.chomp}
      end
    end

    seed = ::Node.new(7)
    one = seed.make(seed, 4, 1)
    two = seed.make(seed, 1, 4)
    puts(one.link(0).read(10))
    puts(two.link(0).read(10))
    CRYSTAL
end

private def check_input_refusal(source : String, message : String) : Nil
  with_input_project(source) do |scratch, project|
    INPUT_BUILDS.each do |profile, optimization|
      output = File.join(scratch, profile + optimization.to_s)
      error = expect_raises(Exception, "ARC product compilation failed") do
        input_compile(scratch, project, output, profile, optimization, "debug")
      end
      error.message.not_nil!.should contain(message)
      File.exists?(output).should be_false
    end
  end
end

private def check_input_result(source : String) : Nil
  with_input_project(source) do |scratch, project|
    oracle = InputBridge.run_pinned(project)
    oracle[:success].should be_true, oracle[:stderr]
    INPUT_BUILDS.each do |profile, optimization|
      output = File.join(scratch, profile + optimization.to_s)
      input_compile(scratch, project, output, profile, optimization, "debug")
      result = InputProduct.arc_run(output)
      {result[:code], result[:stdout]}.should eq({0, oracle[:stdout]}), "#{profile}-#{optimization}"
    end
  end
end

describe "ProductCompiler factories with several Int32 parameters" do
  it "keeps the choices by different parameters apart" do
    oracle = InputBridge.run_pinned(INPUT_PROJECT)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq(INPUT_OUTPUT)
    InputBridge.with_scratch("factory-inputs") do |scratch|
      INPUT_BUILDS.each do |profile, optimization|
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = input_compile(scratch, INPUT_PROJECT, output, profile, optimization, mode)
          # Only this profile selects the value itself inside a factory.
          ir.scan(/%linked_scalar_[\d_]+ = select i1 /).size.should eq(profile.starts_with?("partial") ? 3 : 0), label
          result = InputProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:signal]} #{result[:stderr]}"
          result[:stdout].should eq(INPUT_OUTPUT), label
        end
      end
    end
  end

  it "traps if the parameters lead to the big leaf" do
    {
      {"base.mix(seed, 9, 1)", "base.mix(seed, 9, 6)"},
      {"base.mix(seed, 1, 5)", "base.mix(seed, 1, 6)"},
      {"root.cross(3, base, 4)", "root.cross(4, base, 4)"},
    }.each do |call, changed|
      source = input_text
      source.scan(call).size.should eq(1)
      with_input_project(source.sub(call, changed)) do |scratch, project|
        oracle = InputBridge.run_pinned(project)
        oracle[:success].should be_false, changed
        oracle[:stderr].should contain("Arithmetic overflow (OverflowError)")
        INPUT_BUILDS.each do |profile, optimization|
          output = File.join(scratch, profile + optimization.to_s)
          input_compile(scratch, project, output, profile, optimization, "debug")
          InputProduct.arc_run(output)[:signal].should eq(Signal::TRAP), "#{changed}-#{profile}-#{optimization}"
        end
      end
    end
  end

  it "refuses a linked read past a parameter that only one combination reaches" do
    source = input_node_source(<<-CRYSTAL)
        near = ::Node.new(first)
        far = ::Node.new(second)
        made = ::Node.new(first)
        if first > 3
          made.put(near, 0)
        else
          made.put(far, 0)
        end
        if second > 3
          near.put(far, 0)
        else
          near.put(other, 0)
        end
        made.link(0).link(0).link(0).read(1)
        made
      CRYSTAL
    check_input_refusal(source, "getter must select a fresh local or a final typed reference parameter")
    # With one parameter for both choices, the read never passes the other object.
    source.scan("if second > 3").size.should eq(1)
    check_input_result(source.sub("if second > 3", "if first > 3"))
  end

  it "refuses a linked read after too many combinations of choices" do
    body = String.build do |text|
      text << "    left = ::Node.new(first)\n    right = ::Node.new(second)\n"
      5.times do |index|
        {"first", "second"}.each do |parameter|
          text << "    #{parameter}_#{index} = ::Node.new(#{parameter})\n    if #{parameter} > #{index}\n"
          text << "      #{parameter}_#{index}.put(left, 0)\n    else\n      #{parameter}_#{index}.put(right, 0)\n    end\n"
        end
      end
      text << "    first_0.link(0).read(1)\n    left\n"
    end
    # All links lead to objects of the method itself, so any state can stand for
    # the others.
    known = input_node_source(body)
    check_input_result(known)
    # A link that can lead to the parameter needs every state.
    source = known.sub("second_4.put(left, 0)", "second_4.put(other, 0)")
    source.should_not eq(known)
    check_input_refusal(source, "too many combinations of choices precede this linked read")
    # Without the read, or with one parameter, nothing depends on the combinations.
    check_input_result(source.sub("    first_0.link(0).read(1)\n", ""))
    check_input_result(source.gsub("if second >", "if first >"))
  end
end
