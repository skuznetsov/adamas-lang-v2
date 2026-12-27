require "../support/native_instance_build_matrix"

private alias ParameterlessMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private PARAMETERLESS_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-parameterless-methods", "main.cr"))
private PARAMETERLESS_OUTPUT = "3\n3\n-15\n7\n11\n10\n3\n6\n0\n1000\n10\n2147483647\n13\n5\n8\n11\n21\n"

# A class with an `add` method that takes a parameter, then the given method
# and a program that creates one object.
private def parameterless_source(definition : String, statements : String) : String
  <<-CRYSTAL
    class Item
      def initialize(@value : ::Int32)
      end

      def add(x : ::Int32) : ::Int32
        @value + x
      end

      #{definition.lines.join("\n  ")}
    end

    item = ::Item.new(3)
    #{statements.lines.join("\n")}
    CRYSTAL
end

# `pinned` tells whether pinned Crystal accepts the program that we refuse.
private def refuse_parameterless(definition : String, statements : String, message : String, *, pinned : Bool) : Nil
  ParameterlessMatrix.with_project(parameterless_source(definition, statements)) do |_, project|
    AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(pinned), definition
    expect_raises(Exception, message) do
      AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "parameterless-refusal")
    end
  end
end

describe "native instance methods without parameters" do
  {"debug", "release"}.each do |mode|
    ParameterlessMatrix::BUILDS.each do |build|
      it "runs them in the #{build[0]} #{build[1]} #{mode} build" do
        # LLVM removes the heap allocation of `spare` from the release build.
        ParameterlessMatrix.check(PARAMETERLESS_SOURCE, PARAMETERLESS_OUTPUT, {mode}, stack: mode == "release", builds: {build})
      end
    end
  end

  # The formatter removes empty parentheses, so the fixture has none.
  it "accepts empty parentheses" do
    source = parameterless_source(<<-CRYSTAL, "puts(item.total())\nputs(item.use(1))\nputs(item.total)")
      def total() : ::Int32
        @value += 1
      end

      def use(x : ::Int32) : ::Int32
        other = ::Item.new(x)
        other.total()
        other.total
        other.add(0)
      end
      CRYSTAL
    ParameterlessMatrix.check(source, "4\n3\n5\n")
  end

  it "traps when one overflows" do
    source = parameterless_source("def next_value : ::Int32\n  @value + 2147483645\nend", "puts(item.next_value)")
    ParameterlessMatrix.check(source, nil, counted: true)
  end

  it "resolves a call by its name and number of arguments" do
    total = "def total : ::Int32\n  @value\nend"
    unresolved = "receiver name and arity do not resolve"
    {
      {total, "puts(item.missing)", unresolved},
      {total, "puts(item.add)", unresolved},
      {total, "puts(item.total(1))", unresolved},
      {"#{total}\ndef use(x : ::Int32) : ::Int32\n  other = ::Item.new(x)\n  other.missing\n  x\nend", "puts(item.use(1))",
       "expected a scalar method call on the constructed local"},
    }.each { |definition, statements, message| refuse_parameterless(definition, statements, message, pinned: false) }
  end

  it "refuses the forms that are not compiled yet" do
    supported = "an Int32 method supports only Int32 assignments"
    {
      {"def total : ::Int32\n  add(1)\nend", "puts(item.total)", supported},
      {"def total : ::Int32\n  other = ::Item.new(1)\n  other.add(1)\nend", "puts(item.total)", supported},
      {"def itself_again : ::Item\n  self\nend", "puts(item.itself_again.add(1))", "receiver call must use a local object binding"},
      {"def total : ::Int32\n  @value\nend", "total = item.total\nputs(total)", "object construction requires a source class"},
    }.each { |definition, statements, message| refuse_parameterless(definition, statements, message, pinned: true) }
  end
end
