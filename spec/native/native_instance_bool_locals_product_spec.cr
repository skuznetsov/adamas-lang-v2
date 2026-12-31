require "../support/native_instance_build_matrix"

private alias BoolLocalMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private BOOL_LOCALS_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-bool-locals", "main.cr"))
private BOOL_LOCALS_OUTPUT = "65\n0\n11001\n110\n10011\n5\n0\n15\n97\n-1\n3\n0\n94\n60\n2\n43021\n-5678\n54321\n4\n"

private BOOL_OPERAND    = "a Bool parameter, local or field of an Int32 method stands only in a condition, in an assignment, as a Bool argument or as a Bool result"
private BOOL_MIXED      = "a local or a parameter of an Int32 method holds either Int32 values or Bool values"
private BOOL_FIELD      = "a field of an Int32 method gets a value of its own type, Int32 or Bool"
private BOOL_UNASSIGNED = "an Int32 method reads a local that some path does not assign"
private BOOL_CONDITION  = "a condition in an Int32 method joins comparisons of two Int32 values, Bool parameters, locals and fields, and calls that return a Bool with '&&', '||' and '!'"
private BOOL_STATEMENT  = "an Int32 method supports only Int32 and Bool assignments"

# `pick` returns an Int32 and `test?` a Bool. Both can reach the other methods.
private def bool_local_source(pick : String, test : String) : String
  <<-CRYSTAL
    class Outer
      def initialize(@b : ::Int32)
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

    outer = Outer.new(2)
    puts(outer.run(3, 4))
    CRYSTAL
end

describe "native Bool locals in instance methods" do
  {"debug", "release"}.each do |mode|
    BoolLocalMatrix::BUILDS.each do |build|
      it "runs them in the #{build[0]} #{build[1]} #{mode} build" do
        BoolLocalMatrix.check(BOOL_LOCALS_SOURCE, BOOL_LOCALS_OUTPUT, {mode}, builds: {build}, counted: true)
      end
    end
  end

  {
    {"z = (true)\n    z ? 1 : 2", "z = x > y\n    z", "1\n"},
    {"z = (w = x < y)\n    z && w ? 1 : 2", "(z = x < y)", "101\n"},
    {"z = x < y\n    z = !z\n    !z && any? ? 1 : 2", "return z = x < y", "101\n"},
    {"z = if x > y\n      w = any?\n      w\n    else\n      !any?\n    end\n    z ? 1 : 2", "z = w = any?", "102\n"},
    {"z = x < y && (w = 3) > 2\n    z ? 1 : 2", "z = x > y\n    ((!z) || z)", "101\n"},
    {"z = x > y\n    w = z ? any? : (z = true)\n    z && w ? 1 : 2", "z = x > y\n    z ? any? : z", "1\n"},
    {"z = x > y if any?\n    y", "if x > y\n      z = any?\n    else\n      true\n    end", "104\n"},
    {"z = false\n    while !z\n      x -= 1\n      next if x > 0\n      z = true\n    end\n    x", "z = 5 > x\n    z = z && any? unless y == 0\n    z", "100\n"},
  }.each do |pick, test, output|
    it "runs #{pick.lines.join("; ", &.strip)} and #{test.lines.join("; ", &.strip)}" do
      BoolLocalMatrix.check(bool_local_source(pick, test), output, {"debug", "release"}, counted: true, builds: BoolLocalMatrix::BUILDS.first(1))
    end
  end

  # An assignment evaluates its right side once, where it stands.
  it "traps where the value of a local is evaluated" do
    source = bool_local_source("z = any? || fail?(0)\n    z ? 1 : 2", "z = x > y && fail?(0)\n    z || z")
    BoolLocalMatrix.check(source, "1\n", {"debug", "release"}, counted: true)
    BoolLocalMatrix.check(bool_local_source("z = fail?(0)\n    y", "true"), nil, {"debug", "release"}, error: "Division by 0", counted: true)
  end

  it "calls a method until a local has its name" do
    source = <<-CRYSTAL
      class Cell
        def initialize(@a : ::Int32)
        end

        def big : ::Bool
          @a > 5
        end

        def size : ::Int32
          @a &+ 1
        end

        def pick(x : ::Int32) : ::Int32
          first = big
          big = !first
          size = big ? size() : 7
          big = x > 1 if big
          (first ? 1 : 0) + (big ? 10 : 20) + (self.big ? 100 : 200) + size * 1000
        end

        def flip? : ::Bool
          big = false
          big = big ? big : self.big
          big
        end

        def run(x : ::Int32) : ::Int32
          pick(x) + (flip? ? 100_000 : 0)
        end
      end

      cell = Cell.new(3)
      puts(cell.run(1))
      puts(cell.run(2))
      other = Cell.new(8)
      puts(other.run(2))
      CRYSTAL
    BoolLocalMatrix.check(source, "4220\n4210\n107121\n", {"debug", "release"}, counted: true, builds: BoolLocalMatrix::BUILDS.first(1))
  end

  it "uses them on private objects of a method" do
    source = bool_local_source("z = @b > x\n    z ? @b : y", "z = @b > x\n    !z").sub("  def run(", <<-CRYSTAL + "\n  def run(")
            def fresh(x : ::Int32) : ::Int32
              own = ::Outer.new(x)
              own.run(5, 1)
            end

      CRYSTAL
    BoolLocalMatrix.check(source + "\nputs(outer.fresh(7))\nputs(outer.fresh(2))\n", "104\n7\n101\n", stack: false)
  end

  it "refuses other uses of them" do
    {
      {"z = x > y\n    z", "true", BOOL_OPERAND, false},
      {"z = x > y\n    return z", "true", BOOL_OPERAND, false},
      {"z = x > y\n    x + z", "true", BOOL_OPERAND, false},
      {"z = x > y\n    z += 1\n    y", "true", BOOL_OPERAND, false},
      {"z = x > y\n    add(z)", "true", BOOL_OPERAND, false},
      {"z = x > y\n    @b = z\n    y", "true", BOOL_FIELD, false},
      {"x + (z = x > y)", "true", BOOL_OPERAND, false},
      {"z = x > y\n    z = z\n    y", "true", "an assignment of a variable to itself has no effect", false},
      {"z = x > y && (w = 3) > 2\n    z ? w : 2", "true", BOOL_UNASSIGNED, false},
      {"if x > y\n      z = true\n    end\n    z ? 1 : 2", "true", BOOL_UNASSIGNED, true},
      {"z = x > y\n    z = 3\n    y", "true", BOOL_MIXED, true},
      {"z = 3\n    z = x > y\n    y", "true", BOOL_MIXED, true},
      {"x = x > y\n    y", "true", BOOL_MIXED, true},
      {"z = x > y ? true : 3\n    y", "true", BOOL_CONDITION, true},
      {"z = x > y ? 3 : true\n    y", "true", BOOL_CONDITION, true},
      {"z = x && y\n    y", "true", BOOL_CONDITION, true},
      {"(z = x > y) ? 1 : 2", "true", BOOL_CONDITION, true},
      {"z = x > y\n    z & any? ? 1 : 2", "true", BOOL_CONDITION, true},
      {"z = x > y\n    z\n    y", "true", BOOL_OPERAND, true},
      {"z = x > y\n    z == any? ? 1 : 2", "true", BOOL_OPERAND, true},
      {"z = x > y\n    z ||= any?\n    y", "true", BOOL_STATEMENT, true},
      {"z = nil\n    y", "true", BOOL_STATEMENT, true},
      {"y", "z = x\n    z", BOOL_CONDITION, false},
      {"y", "z = x > y\n    z = x\n    true", BOOL_MIXED, true},
    }.each do |pick, test, message, accepted|
      label = "#{pick} | #{test}"
      BoolLocalMatrix.with_project(bool_local_source(pick, test)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), label
        begin
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "bool-locals")
          fail "accepted #{label}"
        rescue error : Spec::AssertionFailed
          raise error
        rescue error
          error.message.to_s.should contain(message), label
        end
      end
    end
  end
end
