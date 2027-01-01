require "../support/native_instance_build_matrix"

private alias BoolParameterMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private BOOL_PARAMETERS_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-bool-parameters", "main.cr"))
private BOOL_PARAMETERS_OUTPUT = "4\n0\n9\n1011\n111\n1101\n110\n1000\n2100\n101\n202\n5\n-21\n-21\n21\n10\n9\n5625\n5550\n6680\n3966\n-4857\n34\n17\n"

private PARAMETER_OPERAND   = "a Bool in an Int32 method stands only in a condition, in an assignment, as an argument or as a result"
private PARAMETER_MIXED     = "a local or a parameter of an Int32 method holds either Int32 values or Bool values"
private PARAMETER_FIELD     = "a field of an Int32 method gets a value of its own type, Int32 or Bool"
private PARAMETER_CONDITION = "a condition in an Int32 method joins comparisons of two Int32 values, and other Bool values, with '&&', '||' and '!'"
private PARAMETER_STATEMENT = "an Int32 method supports only Int32 and Bool assignments"
private PARAMETER_CALL      = "an Int32 method calls only methods of its own class that take Int32 or Bool values and return an Int32"
private PARAMETER_MAIN      = "a Bool argument of a call in the main program is true or false"

# `pick` has a Bool parameter on each side of an Int32 one. `extra` adds
# methods to `Outer`, and `main` replaces the call of the main program.
private def bool_parameter_source(pick : String, main = "outer.pick(true, 3, false)", extra = "") : String
  <<-CRYSTAL
    class Inner
      def initialize(@a : ::Int32)
      end

      def read(x : ::Int32, on : ::Bool) : ::Int32
        on ? @a : x
      end
    end

    class Outer
      def initialize(@inner : ::Inner, @b : ::Int32)
      end

      def any? : ::Bool
        @b != 0
      end

      def not?(on : ::Bool) : ::Bool
        !on
      end

      def fail?(x : ::Int32) : ::Bool
        10 // x > 1
      end

      def add(x : ::Int32) : ::Int32
        @b += x
      end

      def choose(on : ::Bool, x : ::Int32, y : ::Int32) : ::Int32
        on ? x : y
      end

      def pick(f : ::Bool, x : ::Int32, g : ::Bool) : ::Int32
        #{pick}
      end
      #{extra}
    end

    inner = Inner.new(1)
    outer = Outer.new(inner, 2)
    puts(#{main})
    CRYSTAL
end

describe "native Bool parameters of instance methods" do
  {"debug", "release"}.each do |mode|
    BoolParameterMatrix::BUILDS.each do |build|
      it "runs them in the #{build[0]} #{build[1]} #{mode} build" do
        BoolParameterMatrix.check(BOOL_PARAMETERS_SOURCE, BOOL_PARAMETERS_OUTPUT, {mode}, builds: {build}, counted: true)
      end
    end
  end

  {
    {"choose((f), 1, 2) + choose(!f, 10, 20) + choose(true, 100, 200) + choose(false, 1000, 2000)", "2121\n"},
    {"choose(f && g, 1, 2) + choose(x > 2, 10, 20) + choose(any?, 100, 200) + choose(not?(f), 1000, 2000)", "2112\n"},
    {"choose(f ? g : any?, 1, 2) + (f ? f ? 10 : 20 : 30) + (not?(not?(g)) ? 100 : 200)", "212\n"},
    {"choose f, x, 9", "3\n"},
    {"choose(z = x > 2, z ? 1 : 2, 3) + choose(f = !f, f ? 10 : 20, f ? 30 : 40)", "41\n"},
    {"self.choose(g, 1, 2) + @inner.read(10, f) + @inner.read(20, g || !f)", "23\n"},
    {"g = f = x > 2\n    g && f ? 1 : 2", "1\n"},
    {"until g\n      x += 1\n      g = x > 9 || !f\n    end\n    x", "10\n"},
  }.each do |pick, output|
    it "runs #{pick.lines.join("; ", &.strip)}" do
      BoolParameterMatrix.check(bool_parameter_source(pick), output, {"debug", "release"}, counted: true, builds: BoolParameterMatrix::BUILDS.first(1))
    end
  end

  # Each argument is evaluated once, from left to right, before the call.
  it "traps where an argument is evaluated" do
    order = "x += choose(add(1) > 2, add(10), add(100)) * 1000\n    x + @b"
    BoolParameterMatrix.check(bool_parameter_source(order), "13116\n", {"debug", "release"}, counted: true)
    skipped = "choose(any? || fail?(0), 1, 2) + choose(g && fail?(0), 10, 20)"
    BoolParameterMatrix.check(bool_parameter_source(skipped), "21\n", {"debug", "release"}, counted: true, builds: BoolParameterMatrix::BUILDS.first(1))
    BoolParameterMatrix.check(bool_parameter_source("choose(fail?(0), 1, 2)"), nil, {"debug", "release"}, error: "Division by 0", counted: true)
  end

  it "passes them to private objects of a method" do
    fresh = <<-CRYSTAL

          def run(x : ::Int32) : ::Int32
            pick(x > 3, x, any?)
          end

          def fresh(x : ::Int32) : ::Int32
            own = ::Inner.new(x)
            two = ::Outer.new(own, x)
            two.run(5)
          end
      CRYSTAL
    source = bool_parameter_source("(f ? 100 : 200) + (g ? 10 : 20) + @inner.read(x, f && g)", "outer.fresh(7)", fresh)
    BoolParameterMatrix.check(source + "\nputs(outer.fresh(0))\nputs(outer.run(1))\n", "117\n125\n211\n", stack: false)
  end

  it "refuses other uses of them" do
    {
      {"f", PARAMETER_OPERAND, false},
      {"return f", PARAMETER_OPERAND, false},
      {"x + f", PARAMETER_OPERAND, false},
      {"-f", PARAMETER_OPERAND, false},
      {"add(f)", PARAMETER_OPERAND, false},
      {"choose(f, g, 2)", PARAMETER_OPERAND, false},
      {"choose(x, 1, 2)", PARAMETER_CONDITION, false},
      {"choose(1, 1, 2)", PARAMETER_CONDITION, false},
      {"choose(f, x > 2, 2)", PARAMETER_STATEMENT, false},
      {"choose(f)", PARAMETER_CALL, false},
      {"f = f\n    1", "an assignment of a variable to itself has no effect", false},
      {"@b = f\n    1", PARAMETER_FIELD, true},
      {"f == x ? 1 : 2", PARAMETER_OPERAND, true},
      {"g &&= x\n    1", PARAMETER_OPERAND, true},
      {"g = x\n    1", PARAMETER_MIXED, true},
      {"x = f\n    1", PARAMETER_MIXED, true},
    }.each do |pick, message, accepted|
      refuse_bool_parameter(bool_parameter_source(pick), message, accepted, pick)
    end
  end

  it "refuses other arguments and signatures" do
    {
      {"outer.pick(1, 3, false)", "", PARAMETER_MAIN, false},
      {"outer.pick(nil, 3, false)", "", PARAMETER_MAIN, false},
      {"outer.pick(true, true, false)", "", "admits unsuffixed decimal Int32 literals", false},
      {"outer.pick(!true, 3, false)", "", PARAMETER_MAIN, true},
      {"outer.pick(1 > 2, 3, false)", "", PARAMETER_MAIN, true},
      {"outer.pick(outer.any?, 3, false)", "", PARAMETER_MAIN, true},
      {"outer.not?(true) + 1", "", "instance call must produce Int32 here", false},
      {"outer.look(inner, true)", "def look(i : ::Inner, on : ::Bool) : ::Int32\n    1\n  end", "instance methods require a supported scalar, reference, or reference-tail signature", true},
      {"outer.fresh(7)", "def fresh(x : ::Int32) : ::Int32\n    own = ::Inner.new(x)\n    own.read(2, true)\n  end", "reference store requires a fresh local receiver and a fresh local object", true},
      {"outer.fresh(true)", "def fresh(on : ::Bool) : ::Int32\n    own = ::Inner.new(1)\n    own.read(2, on)\n  end", PARAMETER_STATEMENT, true},
      {"outer.preset(true)", "def preset(on : ::Bool = true) : ::Int32\n    1\n  end", "instance parameters require one exact type and no default/label", true},
      {"outer.free(1)", "def free(x) : ::Int32\n    1\n  end", "instance parameters require one exact type and no default/label", true},
      {"outer.keep(1)", "def keep(@b) : ::Int32\n    1\n  end", "instance parameters require one exact type and no default/label", true},
      {"outer.late(y: 1)", "def late(*, y : ::Int32) : ::Int32\n    1\n  end", "instance methods do not admit block parameters or keyword-only parameters", true},
      {"outer.each(1) { }", "def each(x : ::Int32, &) : ::Int32\n    x\n  end", "instance methods do not admit block parameters or keyword-only parameters", true},
      {"outer.each(1) { }", "def each(x : ::Int32, &block) : ::Int32\n    x\n  end", "instance methods do not admit block parameters or keyword-only parameters", true},
      {"outer.each(1)", "def each(x : ::Int32, &block : ::Int32 -> ::Int32) : ::Int32\n    x\n  end", "instance methods do not admit block parameters or keyword-only parameters", false},
    }.each do |main, extra, message, accepted|
      refuse_bool_parameter(bool_parameter_source("f || g ? x : 1", main, extra), message, accepted, main)
    end
  end
end

private def refuse_bool_parameter(source : String, message : String, accepted : Bool, label : String) : Nil
  BoolParameterMatrix.with_project(source) do |_, project|
    AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), label
    begin
      AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "bool-parameters")
      fail "accepted #{label}"
    rescue error : Spec::AssertionFailed
      raise error
    rescue error
      error.message.to_s.should contain(message), label
    end
  end
end
