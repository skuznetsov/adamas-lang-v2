require "../support/native_instance_build_matrix"

private alias BoolOutputMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private BOOL_OUTPUT_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-bool-output", "main.cr"))
private BOOL_OUTPUT_LINES  = "true\nfalse\n8\ntrue\nfalse\nfalse\ntrue\ntrue\nfalse\nfalse\n10\ntrue\nfalse\ntrue\ntrue\nfalse\n"

private OUTPUT_VALUE = "Int32 expressions admit only literals, checked addition, and resolved instance calls"
private OUTPUT_SHAPE = "puts requires one positional parenthesized source expression"

private def bool_output_source(main : String) : String
  <<-CRYSTAL
    class Cell
      def initialize(@on : ::Bool, @n : ::Int32)
      end

      def on? : ::Bool
        @on
      end

      def fail?(x : ::Int32) : ::Bool
        10 // x > 1
      end

      def big?(x : ::Int32) : ::Bool
        @n > x
      end

      def pick(on : ::Bool) : ::Int32
        on ? @n : 0
      end

    end

    class Holder
      def initialize(@cell : ::Cell)
      end

      def cell(x : ::Int32) : ::Cell
        @cell
      end
    end

    cell = Cell.new(false, 5)
    holder = Holder.new(cell)
    #{main}
    CRYSTAL
end

describe "Bool output of a native main program" do
  it "prints the Bool results of methods" do
    BoolOutputMatrix.check(BOOL_OUTPUT_SOURCE, BOOL_OUTPUT_LINES, {"debug", "release"}, counted: true)
  end

  it "prints one Bool and nothing else" do
    BoolOutputMatrix.check(bool_output_source("puts(cell.on?)\n"), "false\n", {"debug", "release"}, counted: true)
  end

  it "stops in a method before its result is printed" do
    main = "puts(cell.on?)\nputs(cell.fail?(0))\n"
    BoolOutputMatrix.check(bool_output_source(main), nil, {"debug", "release"}, error: "Division by 0", counted: true)
  end

  it "gives each output the type of its value" do
    BoolOutputMatrix.with_project(bool_output_source("puts(cell.on?)\nputs(cell.pick(true))\n")) do |_, project|
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "bool-output")
      program.outputs.map(&.binding.selected_signature).should eq([
        "pinned free ::puts(*objects) : ::Nil with one source-proven ::Bool argument",
        "pinned free ::puts(*objects) : ::Nil with one source-proven ::Int32 argument",
      ])
    end
  end

  it "refuses other uses of a Bool in the main program" do
    {
      {"puts(true)", OUTPUT_VALUE, true},
      {"puts(!cell.on?)", OUTPUT_VALUE, true},
      {"puts(cell.on? && cell.fail?(1))", OUTPUT_VALUE, true},
      {"puts(cell.on? == true)", OUTPUT_VALUE, true},
      {"puts(cell.pick(true) > 2)", OUTPUT_VALUE, true},
      {"puts(1 + cell.on?)", "instance call must produce Int32 here", false},
      {"puts(holder.cell(1))", "instance call must produce Int32 or Bool here", true},
      {"puts(cell.pick(cell.on?))", "a Bool argument of a call in the main program is true or false", true},
      {"puts(cell.on?, cell.on?)", OUTPUT_SHAPE, true},
      {"seen = 0\n::Thread.new { seen = cell.big?(1) }.join\nputs(seen)", "instance call must produce Int32 here", true},
      {"puts(cell.on?.to_s)", "instance call must produce a reference here", true},
    }.each do |main, message, accepted|
      BoolOutputMatrix.with_project(bool_output_source(main + "\nputs(cell.on?)\n")) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), main
        expect_raises(Exception, message) do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "bool-output")
        end
      end
    end
  end

  it "refuses a program that replaces the printing" do
    {
      "class IO\n  def <<(x : ::Bool) : self\n    self << 5\n  end\nend\n"    => "BuiltinTypeReopeningUnsupported",
      "struct Bool\n  def to_s(io : ::IO) : ::Nil\n    io << 1\n  end\nend\n" => "BuiltinTypeReopeningUnsupported",
      "def puts(x : ::Bool) : ::Nil\n  print(1)\nend\n"                       => "RootFreePutsShadowUnsupported",
    }.each do |change, message|
      BoolOutputMatrix.with_project(change + bool_output_source("puts(cell.on?)\n")) do |_, project|
        run = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        run[:success].should be_true, change
        run[:stdout].should_not eq("false\n")
        expect_raises(Exception, message) do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "bool-output")
        end
      end
    end
  end
end
