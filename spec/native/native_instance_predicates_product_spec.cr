require "../support/native_instance_build_matrix"

private alias PredicateMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private PREDICATES_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-predicates", "main.cr"))
private PREDICATES_OUTPUT = "12\n10011\n11110\n10010\n111\n24\n10011\n-1\n10100\n11100\n10100\n0\n25\n808\n5\n3\n8\n3\n808\n"

private PREDICATE_TARGET    = "an Int32 method calls only methods of its own class that take and return Int32 values"
private PREDICATE_CONDITION = "a condition in an Int32 method joins comparisons of two Int32 values and calls that return a Bool with '&&', '||' and '!'"

# `pick` returns an Int32 and `test?` a Bool. Both can reach the other methods.
private def predicate_source(pick : String, test : String) : String
  <<-CRYSTAL
    class Inner
      def initialize(@a : ::Int32)
      end

      def big?(x : ::Int32) : ::Bool
        @a > x
      end
    end

    class Outer
      def initialize(@inner : ::Inner, @b : ::Int32)
      end

      def big?(x : ::Int32) : ::Bool
        @b > x
      end

      def any? : ::Bool
        @b != 0
      end

      def add(x : ::Int32) : ::Int32
        @b += x
      end

      def fail?(x : ::Int32) : ::Bool
        10 // x > 1
      end

      def pick(x : ::Int32, y : ::Int32) : ::Int32
        #{pick}
      end

      def test?(x : ::Int32, y : ::Int32) : ::Bool
        #{test}
      end

      def run(x : ::Int32, y : ::Int32) : ::Int32
        (test?(x, y) ? 100 : 0) + pick(x, y)
      end
    end

    inner = Inner.new(1)
    outer = Outer.new(inner, 2)
    puts(outer.run(3, 4))
    CRYSTAL
end

describe "native instance methods that return a Bool" do
  {"debug", "release"}.each do |mode|
    PredicateMatrix::BUILDS.each do |build|
      it "runs them in the #{build[0]} #{build[1]} #{mode} build" do
        PredicateMatrix.check(PREDICATES_SOURCE, PREDICATES_OUTPUT, {mode}, builds: {build}, counted: true)
      end
    end
  end

  # The formatter would remove the empty parentheses.
  {
    {"any?() ? 1 : 2", "x > y", "1\n"},
    {"self.any? ? 1 : 2", "self.big?(1)", "101\n"},
    {"self.big? 1\n    big? 1\n    y", "@inner.big?(0) && any?", "104\n"},
    {"until !any?\n      @b -= 1\n    end\n    @b", "(true)", "100\n"},
    {"big?(z = 5) && any? ? z : z", "(z = x) > 2 && z < 5", "105\n"},
    {"any? && big?(z = 1) ? z : 9", "!!any?", "101\n"},
    {"((big?(x) || !@inner.big?(x))) ? 1 : 2", "while true\n      return x == 3\n    end", "101\n"},
  }.each do |pick, test, output|
    it "runs #{pick.lines.join("; ", &.strip)} and #{test.lines.join("; ", &.strip)}" do
      PredicateMatrix.check(predicate_source(pick, test), output, {"debug", "release"}, counted: true, builds: PredicateMatrix::BUILDS.first(1))
    end
  end

  # The right side runs only when it decides the result, and a call whose
  # result is not used still runs.
  it "traps only in the calls that run" do
    source = predicate_source("any? || fail?(0) ? 1 : 2", "big?(x) && fail?(0)")
    PredicateMatrix.check(source, "1\n", {"debug", "release"}, counted: true)
    PredicateMatrix.check(predicate_source("fail?(0)\n    y", "true"), nil, {"debug", "release"}, error: "Division by 0", counted: true)
  end

  it "calls them on private objects of a method" do
    source = predicate_source("big?(x) ? @b : y", "@inner.big?(x)").sub("  def run(", <<-CRYSTAL + "\n  def run(")
            def fresh(x : ::Int32) : ::Int32
              inner = ::Inner.new(x)
              own = ::Outer.new(inner, x)
              own.pick(x, 1)
              own.pick(3, 1)
            end

      CRYSTAL
    PredicateMatrix.check(source + "\nputs(outer.fresh(7))\nputs(outer.fresh(2))\n", "4\n7\n1\n", stack: false)
  end

  it "refuses to print one" do
    PredicateMatrix.with_project(predicate_source("y", "true").sub("outer.run(3, 4)", "outer.big?(1)")) do |_, project|
      AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:stdout].should eq("true\n")
      expect_raises(Exception, "InvalidInstanceCallResult") do
        AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "predicate-output")
      end
    end
  end

  it "refuses other uses of a Bool" do
    statement = "an Int32 method supports only Int32 assignments"
    {
      {"big?(x)", "true", PREDICATE_TARGET, false},
      {"return big?(x)", "true", PREDICATE_TARGET, false},
      {"x + big?(x)", "true", PREDICATE_TARGET, false},
      {"add(big?(x))", "true", PREDICATE_TARGET, false},
      {"@b = any?\n    y", "true", PREDICATE_TARGET, false},
      {"z = big?(x)\n    y", "true", PREDICATE_TARGET, true},
      {"big?(x) == true ? 1 : 2", "true", PREDICATE_TARGET, true},
      {"add(1) ? 1 : 2", "true", PREDICATE_CONDITION, true},
      {"any? & big?(x) ? 1 : 2", "true", PREDICATE_CONDITION, true},
      {"true ? 1 : 2", "true", PREDICATE_CONDITION, true},
      {"!any?\n    y", "true", statement, true},
      {"x > y\n    y", "true", statement, true},
      {"any? && big?(z = 5) ? 1 : z", "true", "an Int32 method reads a local that some path does not assign", false},
      {"y", "x", PREDICATE_CONDITION, false},
      {"y", "add(x)", PREDICATE_CONDITION, false},
      {"y", "nil", PREDICATE_CONDITION, false},
      {"y", "return", "a 'return' in an Int32 method needs one value", false},
      {"y", "return x if x > y\n    false", PREDICATE_CONDITION, false},
      {"y", "x > y unless any?", "each arm of a conditional value in an Int32 method needs a value", false},
      {"y", "if x > y\n      true\n    else\n      3\n    end", PREDICATE_CONDITION, false},
      {"y", "z = x > y\n    z", statement, true},
      {"y", "any? == big?(x)", PREDICATE_TARGET, true},
      {"y", "x < y < 5", statement, true},
      {"y", "x > 9 && test?(x, y)", "an Int32 method cannot call itself, directly or through another method", true},
    }.each do |pick, test, message, accepted|
      label = "#{pick} | #{test}"
      PredicateMatrix.with_project(predicate_source(pick, test)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), label
        begin
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "predicates")
          fail "accepted #{label}"
        rescue error : Spec::AssertionFailed
          raise error
        rescue error
          error.message.to_s.should contain(message), label
        end
      end
    end
  end

  # No local, parameter or field of an Int32 method holds a Bool.
  it "refuses a Bool parameter and a Bool field" do
    {
      { {"any? : ::Bool\n    @b != 0", "any?(x : ::Bool) : ::Bool\n    x"}, {"y", "any?(true)"}, PREDICATE_CONDITION },
      { {"inner = Inner", "class Flag\n  def initialize(@on : ::Bool)\n  end\nend\n\nflag = Flag.new(true)\ninner = Inner"}, {"y", "true"}, "class must initialize every field once using Int32 parameters" },
    }.each do |change, bodies, message|
      source = predicate_source(*bodies)
      source.should contain(change[0])
      PredicateMatrix.with_project(source.sub(change[0], change[1])) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should be_true
        expect_raises(Exception, message) do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "predicate-types")
        end
      end
    end
  end
end
