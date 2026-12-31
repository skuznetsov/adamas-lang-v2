require "../support/native_instance_build_matrix"

private alias BoolFieldMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private BOOL_FIELDS_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-bool-fields", "main.cr"))
private BOOL_FIELDS_OUTPUT = "210110\n101001\n1\n210010\n3\n211111\n4\n311110\n0\n301010\n50\n110001\n0\n100101\n6\n700101\n-50\n0\n900101\n6\n5\n-8\n0\n0\n0\n0\n301010\n"

private FIELD_OPERAND   = "a Bool parameter, local or field of an Int32 method stands only in a condition, in an assignment, as a Bool argument or as a Bool result"
private FIELD_TYPE      = "a field of an Int32 method gets a value of its own type, Int32 or Bool"
private FIELD_MIXED     = "a local or a parameter of an Int32 method holds either Int32 values or Bool values"
private FIELD_CONDITION = "a condition in an Int32 method joins comparisons of two Int32 values, Bool parameters, locals and fields, and calls that return a Bool with '&&', '||' and '!'"
private FIELD_STATEMENT = "an Int32 method supports only Int32 and Bool assignments"
private FIELD_NAME      = "an Int32 method uses only its locals and the Int32 and Bool fields of its receiver"
private FIELD_MAIN      = "a Bool argument of a call in the main program is true or false"
private FIELD_BODY      = "initializer body permits only a single direct self write"
private FIELD_CREATE    = "constructor argument requires the exact typed parameter, an earlier local object of its class, a decimal Int32 literal"

# `pick` returns an Int32 and `test?` a Bool. `extra` adds methods to `Outer`,
# `make` replaces the constructor call, and `main` the call of the program.
private def bool_field_source(pick : String, test = "@on", make = "Outer.new(inner, true, 2, false)", main = "outer.run(4)", extra = "", init = "def initialize(@inner : ::Inner, @on : ::Bool, @b : ::Int32, @off : ::Bool)\n  end") : String
  <<-CRYSTAL
    class Inner
      def initialize(@lit : ::Bool, @a : ::Int32)
      end

      def flip : ::Bool
        @lit = !@lit
      end

      def read(x : ::Int32) : ::Int32
        @lit ? @a : x
      end
    end

    class Outer
      #{init}

      def any? : ::Bool
        @b != 0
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

      def pick(x : ::Int32) : ::Int32
        #{pick}
      end

      def test?(x : ::Int32) : ::Bool
        #{test}
      end
      #{extra}
      def run(x : ::Int32) : ::Int32
        code = pick(x) * 1000
        code += 100 if test?(x)
        code += 10 if @on
        @off ? code + 1 : code
      end
    end

    inner = Inner.new(true, 1)
    outer = #{make}
    puts(#{main})
    CRYSTAL
end

describe "native Bool fields of instances" do
  {"debug", "release"}.each do |mode|
    BoolFieldMatrix::BUILDS.each do |build|
      it "runs them in the #{build[0]} #{build[1]} #{mode} build" do
        BoolFieldMatrix.check(BOOL_FIELDS_SOURCE, BOOL_FIELDS_OUTPUT, {mode}, builds: {build}, stack: mode == "release")
      end
    end
  end

  {
    {"(@on ? 1 : 2) + (!@off ? 10 : 20) + (@on && @off ? 100 : 200) + (@off || x > 2 ? 1000 : 2000)", "@on", "1211110\n"},
    {"choose(@on, 1, 2) + choose(!@on, 10, 20) + choose(@off ? @on : any?, 100, 200)", "!@on", "121010\n"},
    {"@on = @off = x > 3\n    f = @on\n    @on = false\n    f ? 1 : 2", "@on || @off", "1101\n"},
    {"@off = if x > 9\n      @on\n    else\n      @inner.flip\n    end\n    @inner.read(7)", "@off = !@off", "7111\n"},
    {"until @off\n      x += 1\n      @off = x > 9 || !@on\n    end\n    x", "@off = x > 3 && @off", "10111\n"},
    {"choose(@on = x > 9, @on ? 1 : 2, @on ? 3 : 4)", "return true if @on\n    @off", "4000\n"},
  }.each do |pick, test, output|
    it "runs #{pick.lines.join("; ", &.strip)}" do
      BoolFieldMatrix.check(bool_field_source(pick, test), output, {"debug", "release"}, counted: true, builds: BoolFieldMatrix::BUILDS.first(1))
    end
  end

  # The value is complete before the field changes, and a trap leaves no store.
  it "stores after the value" do
    order = "@on = !@on && add(1) > 2 || !@on && add(10) > 5 || @on\n    @b"
    BoolFieldMatrix.check(bool_field_source(order), "2110\n", {"debug", "release"}, counted: true)
    skipped = "@on = any? || fail?(0)\n    @off = @off && fail?(0)\n    1"
    BoolFieldMatrix.check(bool_field_source(skipped), "1110\n", {"debug", "release"}, counted: true, builds: BoolFieldMatrix::BUILDS.first(1))
    BoolFieldMatrix.check(bool_field_source("@on = fail?(0)\n    1"), nil, {"debug", "release"}, error: "Division by 0", counted: true)
  end

  it "refuses other uses of them" do
    {
      {"@on", FIELD_OPERAND, false},
      {"return @on", FIELD_OPERAND, false},
      {"x + @on", FIELD_OPERAND, false},
      {"-@on", FIELD_OPERAND, false},
      {"@on += 1\n    1", FIELD_OPERAND, false},
      {"add(@on)", FIELD_OPERAND, false},
      {"choose(@b, 1, 2)", FIELD_CONDITION, false},
      {"@on = x\n    1", FIELD_TYPE, false},
      {"@on = nil\n    1", FIELD_TYPE, false},
      {"@on = @on\n    1", "an assignment of a variable to itself has no effect", false},
      {"@none ? 1 : 2", FIELD_CONDITION, false},
      {"@b = @on\n    1", FIELD_TYPE, true},
      {"@inner = @on\n    1", FIELD_NAME, true},
      {"x = @on\n    1", FIELD_MIXED, true},
      {"@on\n    1", FIELD_OPERAND, true},
      {"@on == @off ? 1 : 2", FIELD_OPERAND, true},
      {"@on & @off ? 1 : 2", FIELD_CONDITION, true},
      {"(@on = x > 2) ? 1 : 2", FIELD_CONDITION, true},
      {"@on ||= x > 2\n    1", FIELD_STATEMENT, true},
    }.each do |pick, message, accepted|
      refuse_bool_field(bool_field_source(pick), message, accepted, pick)
    end
  end

  it "refuses other constructor calls and initializers" do
    {
      {"Outer.new(inner, 1, 2, false)", FIELD_MAIN, false},
      {"Outer.new(inner, nil, 2, false)", FIELD_MAIN, false},
      {"Outer.new(inner, true, true, false)", "admits unsuffixed decimal Int32 literals", false},
      {"Outer.new(inner, !true, 2, false)", FIELD_MAIN, true},
      {"Outer.new(inner, inner.flip, 2, false)", FIELD_MAIN, true},
    }.each do |make, message, accepted|
      refuse_bool_field(bool_field_source("x", make: make), message, accepted, make)
    end
    {
      {"1, x", FIELD_CREATE, false},
      {"x, x", FIELD_CREATE, false},
      {"true, true", FIELD_CREATE, false},
      {"@on, x", FIELD_CREATE, true},
      {"x > 2, x", FIELD_CREATE, true},
    }.each do |arguments, message, accepted|
      extra = "def fresh(x : ::Int32) : ::Int32\n    own = ::Inner.new(#{arguments})\n    own.read(2)\n  end"
      refuse_bool_field(bool_field_source("x", extra: extra, main: "outer.fresh(7)"), message, accepted, arguments)
    end
    body = "def initialize(@inner : ::Inner, @on : ::Bool, @b : ::Int32, @off : ::Bool)\n    @on = false\n  end"
    refuse_bool_field(bool_field_source("x", init: body), FIELD_BODY, true, body)
  end
end

private def refuse_bool_field(source : String, message : String, accepted : Bool, label : String) : Nil
  BoolFieldMatrix.with_project(source) do |_, project|
    AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), label
    begin
      AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "bool-fields")
      fail "accepted #{label}"
    rescue error : Spec::AssertionFailed
      raise error
    rescue error
      error.message.to_s.should contain(message), label
    end
  end
end
