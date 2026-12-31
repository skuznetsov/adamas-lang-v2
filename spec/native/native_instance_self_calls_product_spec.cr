require "../support/native_instance_build_matrix"

private alias SelfCallMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private SELF_CALLS_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-self-calls", "main.cr"))
private SELF_CALLS_OUTPUT = "9\n15\n191920\n20255\n12\n10\n0\n11\n19\n3\n3\n50\n-70\n10\n10\n813\n13\n3\n"

private SELF_CALL_RECURSION = "an Int32 method cannot call itself, directly or through another method"
private SELF_CALL_TARGET    = "an Int32 method calls only methods of its own class that take Int32 or Bool values and return an Int32"

# A class with the given body of `pick` and the methods that it can call.
private def self_call_source(body : String) : String
  <<-CRYSTAL
    class Pair
      def initialize(@a : ::Int32, @b : ::Int32)
      end

      def pick(x : ::Int32, y : ::Int32) : ::Int32
        #{body}
      end

      def add(x : ::Int32) : ::Int32
        @a += x
      end

      def bump : ::Int32
        @b += 1
      end

      def back(x : ::Int32) : ::Int32
        x > 9 ? pick(x, 0) : x
      end

      def made(x : ::Int32) : ::Int32
        own = ::Pair.new(x, x)
        own.add(x)
      end

      def other(x : ::Int32) : ::Int32
        x.abs
      end

      def link(pair : ::Pair) : ::Int32
        3
      end

      def same(x : ::Int32) : ::Pair
        self
      end
    end

    pair = Pair.new(1, 2)
    puts(pair.pick(3, 4))
    CRYSTAL
end

# Methods that each call the one before, `count` calls deep.
private def self_call_ladder(count : Int32) : String
  String.build do |text|
    text << "class Ladder\n  def initialize(@a : ::Int32)\n  end\n\n  def step0(x : ::Int32) : ::Int32\n    @a += x\n  end\n"
    1.upto(count) { |index| text << "\n  def step#{index}(x : ::Int32) : ::Int32\n    step#{index - 1}(x) + 1\n  end\n" }
    text << "end\n\nladder = Ladder.new(1)\nputs(ladder.step#{count}(1))\n"
  end
end

describe "native instance calls on self" do
  {"debug", "release"}.each do |mode|
    SelfCallMatrix::BUILDS.each do |build|
      it "runs them in the #{build[0]} #{build[1]} #{mode} build" do
        SelfCallMatrix.check(SELF_CALLS_SOURCE, SELF_CALLS_OUTPUT, {mode}, builds: {build}, counted: true)
      end
    end
  end

  # The formatter removes the empty parentheses.
  it "reads a local before a method of the same name" do
    body = "bump = 5\n    bump() + bump * 10 + self.bump() * 100 + self.bump * 1000"
    SelfCallMatrix.check(self_call_source(body), "5453\n", counted: true)
  end

  it "calls them from a method with an object of its own" do
    source = self_call_source("add(bump) &* 100 &+ add(y) &+ @b").sub("own.add(x)\n", "own.pick(x, 5)\n        own.add(1)\n")
    source += "\nputs(pair.made(7))\n"
    SelfCallMatrix.check(source, "411\n21\n", stack: false)
  end

  {
    {"add(2147483647)", "Arithmetic overflow"},
    {"x // add(-1)", "Division by 0"},
  }.each do |body, error|
    it "traps in #{body}" do
      SelfCallMatrix.check(self_call_source(body), nil, {"debug", "release"}, error: error, counted: true)
    end
  end

  it "accepts 64 nested calls" do
    SelfCallMatrix.check(self_call_ladder(64), "66\n", {"release"}, counted: true, builds: SelfCallMatrix::BUILDS.first(1))
    SelfCallMatrix.with_project(self_call_ladder(65)) do |_, project|
      expect_raises(Exception, "Int32 methods nest more than 64 calls deep") do
        AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "self-call-ladder")
      end
    end
  end

  # Two calls at each level reach the last method 2 ** 60 times. The value of
  # the first one decides that no such call runs.
  it "compiles methods that share the ones they call" do
    source = self_call_ladder(60).gsub(/step(\d+)\(x\) \+ 1/) { "x > 5 ? step#{$1}(x) + step#{$1}(x) : 7" }
    SelfCallMatrix.check(source, "7\n", {"release"}, counted: true)
  end

  it "refuses other calls" do
    supported = "an Int32 method supports only Int32 and Bool assignments"
    {
      {"x > 9 ? pick(x, y) : 0", SELF_CALL_RECURSION, true},
      {"back(x)", SELF_CALL_RECURSION, true},
      {"made(x)", "an Int32 method without objects cannot call one that creates objects", true},
      {"other(x)", "method expression must be an exact supported binary Int32 operator", true},
      {"link(self)", SELF_CALL_TARGET, true},
      {"same(x)\n    x", SELF_CALL_TARGET, true},
      {"initialize(x, y)\n    3", SELF_CALL_TARGET, true},
      {"puts(x)\n    x", SELF_CALL_TARGET, true},
      {"nothing(x)", SELF_CALL_TARGET, false},
      {"add(x, y)", SELF_CALL_TARGET, false},
      {"add", SELF_CALL_TARGET, false},
      {"bump(1)", SELF_CALL_TARGET, false},
      {"add x: 1", supported, true},
      {"add(*{1})", supported, true},
      {"add(x) { }", supported, false},
      {"add(nil)", supported, false},
      {"add(add(x) > 1 ? nil : 3)", supported, false},
      {"(self).add(x)", "method expression must be an exact supported binary Int32 operator", true},
      {"pair = ::Pair.new(x, y)\n    add(x)", "expected a scalar method call on the constructed local", true},
    }.each do |body, message, accepted|
      SelfCallMatrix.with_project(self_call_source(body)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), body
        begin
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "self-calls")
          fail "accepted #{body}"
        rescue error : Spec::AssertionFailed
          raise error
        rescue error
          error.message.to_s.should contain(message), body
        end
      end
    end
  end
end
