require "../support/native_instance_build_matrix"

private alias BoolOperatorMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private BOOL_OPERATORS_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-bool-operators", "main.cr"))
private BOOL_OPERATORS_OUTPUT = "5555\n256\n10\n1000\n110110\n110110\n1011\n1110\n1011\n1111\n122\n111\n212\n201\n-300\n311\n-300\n22110\n22710\n13710\n"

private OPERATOR_OPERAND   = "a Bool in an Int32 method stands only in a condition, in an assignment, as an argument or as a result, and with another Bool in '==', '!=', '&', '|' and '^'"
private OPERATOR_CONDITION = "a condition in an Int32 method joins comparisons of two Int32 values, and other Bool values, with '&&', '||' and '!'"
private OPERATOR_STATEMENT = "an Int32 method supports only Int32 and Bool assignments"
private OPERATOR_LOCAL     = "an Int32 method reads a local that some path does not assign"
private OPERATOR_CHAIN     = "an Int32 method does not support a chain of comparisons such as 'a < b < c'"

# `add` counts its calls in `@b`, and `fail?` can trap.
private def bool_operator_source(pick : String, test = "@on") : String
  <<-CRYSTAL
    class Cell
      def initialize(@on : ::Bool, @b : ::Int32, @off : ::Bool)
      end

      def add(x : ::Int32) : ::Int32
        @b += x
      end

      def fail?(x : ::Int32) : ::Bool
        10 // x > 1
      end

      def pick(x : ::Int32, f : ::Bool) : ::Int32
        #{pick}
      end

      def test?(x : ::Int32, f : ::Bool) : ::Bool
        #{test}
      end

      def run(x : ::Int32) : ::Int32
        code = pick(x, true) * 1000
        code += 100 if test?(x, false)
        code += 10 if @on
        @off ? code + 1 : code
      end
    end

    cell = Cell.new(true, 2, false)
    puts(cell.run(4))
    CRYSTAL
end

describe "native operators between Bool values" do
  {"debug", "release"}.each do |mode|
    BoolOperatorMatrix::BUILDS.each do |build|
      it "runs them in the #{build[0]} #{build[1]} #{mode} build" do
        BoolOperatorMatrix.check(BOOL_OPERATORS_SOURCE, BOOL_OPERATORS_OUTPUT, {mode}, builds: {build}, counted: true)
      end
    end
  end

  {
    {"(@on & f ? 1 : 2) + (@off | (x > 9) == f ? 10 : 20)", "@on ^ f", "21110\n"},
    {"(true & @on) == !(f ^ false) ? 1 : 2", "@on == true", "2110\n"},
    {"a = b = f & @on\n    a ^= (b &= x > 9)\n    (a ? 1 : 2) + (b ? 10 : 20)", "(@off = @on) & f", "21011\n"},
    {"(@on == f) == @off ? 1 : 2", "@on == @off | !f", "2110\n"},
    {"@off |= f == @on\n    @on &= x > 9\n    x", "@on != @off", "4101\n"},
    {"if last = (x > 3) & f\n      x += 1 if last\n    end\n    last ? x : 0", "!(@on & f)", "5110\n"},
    {"until @off = @on & (x > 9)\n      x += 1\n    end\n    x", "f || (f ^= @off)", "10111\n"},
    {"unless (f ? @off : @on) | @off\n      x = 7\n    end\n    x", "return f if @on == f\n    @on", "7110\n"},
    {"f &&= @off ||= x > 3\n    f ? 1 : 2", "f ||= @off", "1111\n"},
  }.each do |pick, test, output|
    it "runs #{pick.lines.join("; ", &.strip)}" do
      BoolOperatorMatrix.check(bool_operator_source(pick, test), output, {"debug", "release"}, counted: true, builds: BoolOperatorMatrix::BUILDS.first(1))
    end
  end

  it "evaluates both sides from left to right, or only the sides that it needs" do
    {
      {"(add(1) > 9) & (add(10) > 9) ? 0 : @b", "13110\n"},
      {"(add(1) > 2) | (add(x) > 7) ? @b : 0", "7110\n"},
      {"(add(1) > 2) == (add(@b) > 5) ? @b : 0", "6110\n"},
      {"(add(1) > 9) && (add(10) > 9) ? 0 : @b", "3110\n"},
      {"@on ||= add(1) > 0\n    @off &&= add(10) > 0\n    @b", "2110\n"},
      {"@off ||= add(1) > 0\n    @on &&= add(10) > 90\n    @b", "13001\n"},
      {"@on || add(1) > 0\n    @off || add(10) > 0\n    x > 9 && add(100) > 0\n    add(1000) & 1 == 0\n    @b", "1012110\n"},
      {"@off &&= fail?(0)\n    @on ||= fail?(0)\n    @off && fail?(0)\n    1", "1110\n"},
    }.each do |pick, output|
      BoolOperatorMatrix.check(bool_operator_source(pick), output, {"debug", "release"}, counted: true, builds: BoolOperatorMatrix::BUILDS.first(1))
    end
    {"@off & fail?(0) ? 1 : 2", "@on | fail?(0)\n    1", "@on &&= fail?(0)\n    1"}.each do |pick|
      BoolOperatorMatrix.check(bool_operator_source(pick), nil, {"debug", "release"}, error: "Division by 0", counted: true, builds: BoolOperatorMatrix::BUILDS.first(2))
    end
  end

  # Pinned Crystal compares a Bool with an Int32: they are never equal.
  it "refuses other operands" do
    {
      {"@on & x ? 1 : 2", OPERATOR_OPERAND, false},
      {"x & @on ? 1 : 2", OPERATOR_OPERAND, false},
      {"@on | x > 2 ? 1 : 2", OPERATOR_OPERAND, false},
      {"@on < f ? 1 : 2", OPERATOR_OPERAND, false},
      {"@on + f ? 1 : 2", OPERATOR_CONDITION, false},
      {"@on &+ f", OPERATOR_OPERAND, false},
      {"@on & f", OPERATOR_OPERAND, false},
      {"x + (@on ^ f)", OPERATOR_OPERAND, false},
      {"@on &= x\n    1", OPERATOR_OPERAND, false},
      {"@on += f\n    1", OPERATOR_OPERAND, false},
      {"@on <<= f\n    1", OPERATOR_OPERAND, false},
      {"x &= f\n    1", OPERATOR_OPERAND, false},
      {"@on ||= @on\n    1", "an assignment of a variable to itself has no effect", false},
      {"(z = f) | (w = @on)\n    w ? 1 : 2", nil, true},
      {"@off ||= (z = f)\n    z ? 1 : 2", OPERATOR_LOCAL, true},
      {"@on == f == @off ? 1 : 2", OPERATOR_CHAIN, true},
      {"(@on != f != @off) | f ? 1 : 2", OPERATOR_CHAIN, true},
      {"x == 4 == f ? 1 : 2", OPERATOR_CHAIN, true},
      {"x > 1 == f ? 1 : 2", OPERATOR_STATEMENT, false},
      {"@on == x ? 1 : 2", OPERATOR_OPERAND, true},
      {"1 != @on ? 1 : 2", OPERATOR_OPERAND, true},
      {"@on ||= x\n    1", OPERATOR_OPERAND, false},
      {"x ||= 3\n    x", OPERATOR_STATEMENT, true},
      {"if z = x\n      1\n    else\n      2\n    end", OPERATOR_CONDITION, true},
      {"@on && x\n    1", OPERATOR_CONDITION, true},
    }.each do |pick, message, accepted|
      BoolOperatorMatrix.with_project(bool_operator_source(pick)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), pick
        begin
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "bool-operators")
          fail "accepted #{pick}" if message
        rescue error : Spec::AssertionFailed
          raise error
        rescue error
          raise error unless message
          error.message.to_s.should contain(message), pick
        end
      end
    end
  end
end
