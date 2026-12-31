require "../support/native_instance_build_matrix"

private alias LinkedCallMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private LINKED_CALLS_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-linked-calls", "main.cr"))
private LINKED_CALLS_OUTPUT = "3\n904\n101011\n5\n41\n-1\n43\n44451\n46060\n1\n2\n3\n4\n5\n5\n12559\n"

private LINKED_CYCLES_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-linked-cycles", "main.cr"))
private LINKED_CYCLES_OUTPUT = "30707\n71212\n7\n121203\n121205\n7\n121818\n5\n"

private LINKED_CALL_TARGET = "an Int32 method calls only methods of the object in a reference field that take Int32 or Bool values and return an Int32"

# A holder with the given body of `pick`, and the methods that it can reach.
private def linked_call_source(body : String) : String
  <<-CRYSTAL
    class Inner
      def initialize(@a : ::Int32)
        @link = self
      end

      def add(x : ::Int32) : ::Int32
        @a += x
      end

      def read : ::Int32
        @a
      end

      def down(x : ::Int32) : ::Int32
        x > 0 ? @link.down(x - 1) : @a
      end

      def made(x : ::Int32) : ::Int32
        own = ::Inner.new(x)
        own.add(x)
      end

      def same(x : ::Int32) : ::Inner
        self
      end

      def store(item : ::Inner, x : ::Int32) : ::Int32
        @link = item
        3
      end
    end

    class Outer
      def initialize(@inner : ::Inner, @b : ::Int32)
      end

      def pick(x : ::Int32, y : ::Int32) : ::Int32
        #{body}
      end

      def back(x : ::Int32) : ::Int32
        x > 9 ? pick(x, 0) : x
      end
    end

    inner = Inner.new(1)
    outer = Outer.new(inner, 2)
    puts(outer.pick(3, 4))
    CRYSTAL
end

# Objects that each call the one before, `count` links deep.
private def linked_call_ladder(count : Int32) : String
  String.build do |text|
    text << "class Step0\n  def initialize(@a : ::Int32)\n  end\n\n  def run(x : ::Int32) : ::Int32\n    @a += x\n  end\nend\n"
    1.upto(count) { |index| text << "\nclass Step#{index}\n  def initialize(@a : ::Step#{index - 1})\n  end\n\n  def run(x : ::Int32) : ::Int32\n    @a.run(x) + 1\n  end\nend\n" }
    text << "\nstep0 = Step0.new(1)\n"
    1.upto(count) { |index| text << "step#{index} = Step#{index}.new(step#{index - 1})\n" }
    text << "puts(step#{count}.run(1))\n"
  end
end

describe "native instance calls on the object in a field" do
  {"debug", "release"}.each do |mode|
    LinkedCallMatrix::BUILDS.each do |build|
      it "runs them in the #{build[0]} #{build[1]} #{mode} build" do
        LinkedCallMatrix.check(LINKED_CALLS_SOURCE, LINKED_CALLS_OUTPUT, {mode}, builds: {build}, counted: true)
      end

      it "runs them through cycles in the #{build[0]} #{build[1]} #{mode} build" do
        LinkedCallMatrix.check(LINKED_CYCLES_SOURCE, LINKED_CYCLES_OUTPUT, {mode}, builds: {build})
      end
    end
  end

  # The holder and its link are objects of the method, so no one else sees
  # what the call changes.
  it "calls them on private objects of a method" do
    source = linked_call_source("@inner.add(x) &* 10 &+ @b").sub("  def back(", <<-CRYSTAL + "\n  def back(")
            def fresh(x : ::Int32) : ::Int32
              inner = ::Inner.new(x)
              own = ::Outer.new(inner, x)
              own.pick(x, 1)
              own.pick(5, 1)
              inner.add(x)
            end

            def shared(item : ::Inner, x : ::Int32) : ::Int32
              own = ::Outer.new(item, x)
              own.pick(x, 1)
            end

      CRYSTAL
    source += "\nputs(outer.fresh(7))\nputs(outer.shared(inner, 6))\nputs(inner.read)\n"
    LinkedCallMatrix.check(source, "42\n26\n106\n10\n", stack: false)
  end

  {
    {"@inner.add(2147483647)", "Arithmetic overflow"},
    {"x // @inner.add(-1)", "Division by 0"},
  }.each do |body, error|
    it "traps in #{body}" do
      LinkedCallMatrix.check(linked_call_source(body), nil, {"debug", "release"}, error: error)
    end
  end

  it "accepts 64 nested calls" do
    LinkedCallMatrix.check(linked_call_ladder(64), "66\n", {"release"}, counted: true, builds: LinkedCallMatrix::BUILDS.first(1))
    LinkedCallMatrix.with_project(linked_call_ladder(65)) do |_, project|
      expect_raises(Exception, "Int32 methods nest more than 64 calls deep") do
        AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "linked-call-ladder")
      end
    end
  end

  it "refuses such a call on a joined thread" do
    source = linked_call_source("@inner.add(x) + @b").sub("puts(outer.pick(3, 4))", <<-CRYSTAL)
      result = 0
      ::Thread.new { result = outer.back(3) }.join
      puts(result)
      CRYSTAL
    source = source.sub("x > 9 ? pick(x, 0) : x", "@inner.add(x)")
    LinkedCallMatrix.with_project(source) do |_, project|
      AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:stdout].should eq("4\n")
      expect_raises(Exception, "worker method limited to a field read and wrapping Int32 arithmetic") do
        AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "linked-call-thread")
      end
    end
  end

  it "refuses other calls" do
    recursion = "an Int32 method cannot call itself, directly or through another method"
    supported = "an Int32 method supports only Int32 and Bool assignments"
    {
      {"@inner.down(x)", recursion, true},
      {"x > 9 ? back(@inner.add(x)) : 0", recursion, true},
      {"@inner.made(x)", "an Int32 method without objects cannot call one that creates objects", true},
      {"@inner.same(x)\n    x", LINKED_CALL_TARGET, true},
      {"@inner.store(@inner, x)", LINKED_CALL_TARGET, true},
      {"@inner.nothing(x)", LINKED_CALL_TARGET, false},
      {"@inner.add(x, y)", LINKED_CALL_TARGET, false},
      {"@inner.add", LINKED_CALL_TARGET, false},
      {"@inner.read(1)", LINKED_CALL_TARGET, false},
      {"@b.abs", LINKED_CALL_TARGET, true},
      {"@inner.add x: 1", supported, true},
      {"@inner.add(*{1})", supported, true},
      {"@inner.add(x) { }", supported, false},
      {"@inner.add(nil)", supported, false},
      {"@inner.same(x).add(x)", "method expression must be an exact supported binary Int32 operator", true},
      {"(@inner).add(x)", "method expression must be an exact supported binary Int32 operator", true},
      {"item = @inner\n    item.add(x)", "method allocation requires an exact constructor of a known class", true},
    }.each do |body, message, accepted|
      LinkedCallMatrix.with_project(linked_call_source(body)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), body
        begin
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "linked-calls")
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
