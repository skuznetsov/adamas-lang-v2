require "../support/native_instance_build_matrix"

private alias StraightProduct = AdamasV2::SpecSupport::ArcProduct
private alias StraightBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias StraightMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private STRAIGHT_OUTPUT = "137\n63\n3\n4\n2147483647\n4\n8\n-41\n49\n-13\n-13\n-12\n2\n7\n108\n1\n-2147483647\n92\n"

private def straight_text : String
  File.read(File.join(__DIR__, "fixtures", "instance-straight-methods", "main.cr"))
end

private def pair_class(methods : String, statements : String) : String
  <<-CRYSTAL
    class Pair
      def initialize(@a : ::Int32, @b : ::Int32)
      end

    #{methods}
    end

    #{statements}
    CRYSTAL
end

private def refuse(source : String, message : String) : Nil
  StraightMatrix.with_project(source) do |_, project|
    StraightBridge.run_pinned(project)[:success].should be_true, source
    expect_raises(Exception, message) do
      AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "straight-refusal")
    end
  end
end

describe "ProductCompiler Int32 methods without a loop" do
  {"debug", "release"}.each do |mode|
    it "runs locals, several parameters and nested arithmetic in #{mode} builds" do
      StraightMatrix.check(straight_text, STRAIGHT_OUTPUT, {mode}, counted: true)
    end
  end

  it "runs the same methods from Adamas source" do
    StraightMatrix.check(straight_text, STRAIGHT_OUTPUT, counted: true, root: "main.adm")
  end

  # The optimizer repeats such a method in the caller, where each value of the
  # call must reach its own parameter.
  it "passes every value of a call to a method with one field read" do
    methods = <<-CRYSTAL
        def mix(x : ::Int32, y : ::Int32) : ::Int32
          @a * x - y
        end

        def last(x : ::Int32, y : ::Int32, z : ::Int32) : ::Int32
          z &- @b
        end

        def over(x : ::Int32, y : ::Int32) : ::Int32
          (@a + x) // y
        end

        def run(x : ::Int32, y : ::Int32) : ::Int32
          own = ::Pair.new(x, 5)
          own.mix(y, x)
          own.mix(y &+ 1, x &- 7)
          own.last(y, 8, x &+ 40)
          own.over(y, 3)
          own.CALL
        end
      CRYSTAL
    statements = "pair = Pair.new(1, 2)\nputs(pair.mix(6, 2))\nputs(pair.last(1, 2, 3))\nputs(pair.run(9, 4))\n"
    {"mix(y, x)" => 27, "mix(y &+ 1, x &- 7)" => 43, "last(y, 8, x &+ 40)" => 44, "over(y, 3)" => 4}.each do |call, value|
      StraightMatrix.check(pair_class(methods.sub("CALL", call), statements), "4\n1\n#{value}\n")
    end
    {"over(y, 0)" => "Division by 0", "mix(2147483647, 1)" => "Arithmetic overflow"}.each do |call, error|
      StraightMatrix.check(pair_class(methods.sub("CALL", call), statements), nil, error: error)
    end
  end

  it "keeps the fields out of memory except for the stack image of a general method" do
    StraightBridge.with_scratch("straight-facts") do |scratch|
      source = pair_class(<<-CRYSTAL, "pair = Pair.new(1, 2)\nputs(pair.old(3))\nputs(pair.new_shape(3))\n")
          def plain(x : ::Int32) : ::Int32
            @a = @a &+ x
            @a + x
          end

          def nested(x : ::Int32) : ::Int32
            @a = @a &+ x
            @a + (x &+ 1)
          end

          def old(x : ::Int32) : ::Int32
            own = ::Pair.new(x, 5)
            own.plain(x)
          end

          def new_shape(x : ::Int32) : ::Int32
            own = ::Pair.new(x, 5)
            own.nested(x)
          end
        CRYSTAL
      File.write(File.join(scratch, "main.cr"), source)
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(scratch, "straight-facts")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(StraightProduct.arc_manifest(scratch, "bdwgc-8.2.12-virtual-graph-locals-v1"))
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      schedule = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields,
        max_escape_operations: 65536, max_field_operations: 65536)
      {"old" => 0, "new_shape" => 1}.each do |name, images|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        schedule.scalarized?(ir).should be_true, name
        ir.operations.count { |operation| schedule.image_calls.has_key?(operation) }.should eq(images), name
      end
    end
  end

  # The older shape needs an explicit `else` and a comparison with zero or the parameter.
  it "runs other branches in a method called on a local object" do
    text = File.read(File.join(__DIR__, "fixtures", "instance-bridge-field-join", "main.cr"))
    {
      {"    else\n      @value = @value &- delta\n      @other = delta\n", "", "7\n-11\n13\n3\n2147483645\n"},
      {"    else\n      @value = @value &- delta\n", "    elsif delta > 0\n      @other = delta\n    else\n      @value = @value &- delta\n", "7\n-2\n13\n3\n-2147483642\n"},
      {"@value > 0", "@value > 8", "7\n-2\n7\n17\n-2147483642\n"},
    }.each do |before, after, output|
      changed = text.sub(before, after)
      changed.should_not eq(text)
      StraightMatrix.check(changed, output, {"debug", "release"})
    end
  end

  it "passes several arguments from a method with an object of its own" do
    source = pair_class(<<-CRYSTAL, "pair = Pair.new(1, 2)\nputs(pair.fresh(3, 20))\nputs(pair.fresh(-3, 4))\nputs(pair.weighted(0, 0, 0))\n")
        def weighted(x : ::Int32, y : ::Int32, z : ::Int32) : ::Int32
          @a = @a &+ y
          total = (x &+ x) &+ y
          (total &- z) &+ @a
        end

        def fresh(x : ::Int32, y : ::Int32) : ::Int32
          own = ::Pair.new(x, 5)
          own.weighted(x, y, 100)
          own.weighted(x &- 1, 7, y + x)
        end
      CRYSTAL
    StraightMatrix.check(source, "18\n6\n1\n", {"debug", "release"})
  end

  it "traps on overflow in a discarded sum and in a condition" do
    source = pair_class(<<-CRYSTAL, "pair = Pair.new(7, 0)\n")
        def discarded(x : ::Int32, y : ::Int32) : ::Int32
          x + y
          @a
        end

        def condition(x : ::Int32) : ::Int32
          best = 1
          if x + 1 > @a
            best = 2
          end
          best
        end

        # Only the arm that runs can overflow.
        def guarded(x : ::Int32) : ::Int32
          best = 5
          if 2147483600 > x
            best = x + 47
          end
          best
        end
      CRYSTAL
    fits = source + "puts(pair.discarded(2147483646, 1))\nputs(pair.condition(2147483646))\nputs(pair.guarded(2147483647))\n"
    StraightMatrix.check(fits, "7\n2\n5\n", {"release"}, counted: true)
    {"discarded(2147483647, 1)", "discarded(-2147483648, -1)", "condition(2147483647)"}.each do |call|
      StraightMatrix.check(source + "puts(pair.#{call})\n", nil, {"release"}, counted: true)
    end
  end

  it "refuses other bodies" do
    call = "pair = Pair.new(1, 2)\nputs(pair.pick(3, 4))\n"
    supported = "an Int32 method supports only Int32 and Bool assignments"
    {
      {"x = +y\n    x", supported},
      {"+x", supported},
      {"best = 0x10\n    best", supported},
      {"best = x\n    best ||= y\n    best", supported},
      {"best = x > y ? x : nil\n    x", supported},
      {"best = if x > y\n      x\n    end\n    x", "each arm of a conditional value in an Int32 method needs a value"},
      {"best = y\n    if x & y\n      best = x\n    end\n    best", "a condition in an Int32 method joins comparisons of two Int32 values"},
      {"if x > y\n      best = x\n    end\n    best || 0", supported},
      {"best = x\n    best.abs", "method allocation requires an exact constructor"},
    }.each do |body, message|
      refuse(pair_class("  def pick(x : ::Int32, y : ::Int32) : ::Int32\n    #{body}\n  end\n", call), message)
    end
    unassigned = "    if x > y\n      best = x\n    end\n    best\n"
    StraightMatrix.with_project(pair_class("  def pick(x : ::Int32, y : ::Int32) : ::Int32\n#{unassigned}  end\n", call)) do |_, project|
      expect_raises(Exception, "an Int32 method reads a local that some path does not assign") do
        AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "straight-refusal")
      end
    end
  end
end
