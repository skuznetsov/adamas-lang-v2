require "../support/native_instance_build_matrix"

private alias ArrayMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private alias ArrayBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private ARRAY_FIELDS_OUTPUT = "0\n107\n107\n107\n0\n0\n63\n0\n9\n8\n7\n0\n9\n18\n528\n21\n3\n101\n101\n"

private def array_text : String
  File.read(File.join(__DIR__, "fixtures", "instance-array-fields", "main.cr"))
end

# One array of the given length, with a write and a read at any index.
private def one_array(length : Int32, body : String, calls : String) : String
  <<-CRYSTAL
    class Row
      def initialize
        @cells = StaticArray(::Int32, #{length}).new(0)
      end

      def at(index : ::Int32) : ::Int32
        #{body}
      end
    end

    row = Row.new
    #{calls}
    CRYSTAL
end

private def replaced(source : String, before : String, after : String) : String
  source.scan(before).size.should eq(1), before
  source.sub(before, after)
end

# Crystal accepts every source and this compiler refuses it. One pinned run
# checks all sources, each in its own module. A source that changes a type of
# the standard library must come alone.
private def check_refusals(cases) : Nil
  modules = cases.map_with_index do |(source, _), index|
    cases.size == 1 ? source : "module Case#{index}\n#{source.gsub(/(?<!\w)::Row/, "::Case#{index}::Row")}\nend\n"
  end
  ArrayMatrix.with_project(modules.join) do |_, project|
    pinned = ArrayBridge.run_pinned(project)
    pinned[:success].should be_true, pinned[:stderr]
  end
  cases.each do |source, message|
    ArrayMatrix.with_project(source) do |_, project|
      expect_raises(Exception, message) do
        AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "array-fields-refusal")
      end
    end
  end
end

describe "ProductCompiler Int32 array fields" do
  {"debug", "release"}.each do |mode|
    it "runs reads and writes of array fields in #{mode} builds" do
      ArrayMatrix.check(array_text, ARRAY_FIELDS_OUTPUT, {mode})
    end
  end

  {
    {"get(8)", "@cells[index]", 8},
    {"get(9) from the end", "@cells[0 &- index]", 9},
    {"get(2147483647)", "@cells[index]", 2147483647},
    {"get(-2147483648)", "@cells[-2147483648]", 0},
    {"a store at the end", "@cells[index] = 1", 8},
    {"a store before the start", "@cells[0 &- index] = 1", 9},
    {"a literal past the end", "@cells[8]", 0},
    {"a literal before the start", "@cells[-9]", 0},
    {"a discarded read", "@cells[index]\n    7", 8},
  }.each do |name, body, index|
    it "traps on #{name}" do
      ArrayMatrix.check(one_array(8, body, "puts(row.at(#{index}))"), nil, index == 8 ? {"debug", "release"} : {"release"}, error: "Index out of bounds (IndexError)", counted: true)
    end
  end

  it "passes several Int32 arguments in source order" do
    source = <<-CRYSTAL
      class Row
        def initialize(@total : ::Int32)
          @cells = StaticArray(::Int32, 8).new(0)
        end

        def set(index : ::Int32, value : ::Int32) : ::Int32
          @cells[index] = value
        end

        def put(value : ::Int32, index : ::Int32) : ::Int32
          old = @cells[index]
          @cells[index] = value
          old
        end

        def swap(left : ::Int32, right : ::Int32) : ::Int32
          kept = @cells[left]
          @cells[left] = @cells[right]
          @cells[right] = kept
        end

        def sum(from : ::Int32, count : ::Int32, step : ::Int32, start : ::Int32) : ::Int32
          total = start
          index = from
          left = count
          while left > 0
            total = total + @cells[index]
            index = index &+ step
            left = left &- 1
          end
          total
        end

        # The loop alone selects the lane, and one parameter is not used.
        def scale(value : ::Int32, unused : ::Int32, times : ::Int32) : ::Int32
          left = times
          while left > 0
            @total = @total + value
            left = left &- 1
          end
          @total &- times
        end
      end

      row = Row.new(100)
      puts(row.set(2, 7))
      puts(row.set(-1, 40))
      puts(row.put(5, 2))
      puts(row.put(6, 5))
      puts(row.swap(2, 7))
      puts(row.sum(0, 8, 1, 1000))
      puts(row.sum(-1, 3, -2, 0))
      puts(row.sum(2, 1, 0, 0))
      puts(row.scale(3, 50, 4))
      puts(row.scale(4, 50, 3))
      puts(row.scale(1, 2, 0))
      CRYSTAL
    ArrayMatrix.check(source, "7\n40\n7\n0\n5\n1051\n11\n40\n108\n121\n124\n", {"debug", "release"}, counted: true)
    trap = "Index out of bounds (IndexError)"
    ArrayMatrix.check(source + "\nputs(row.set(8, 1))\n", nil, {"release"}, error: trap, counted: true)
    ArrayMatrix.check(source + "\nputs(row.sum(0, 5, 2, 0))\n", nil, {"release"}, error: trap, counted: true)
  end

  it "refuses other uses of several parameters" do
    source = one_array(8, "@cells[index] = value", "puts(row.at(1, 2))").sub("at(index : ::Int32)", "at(index : ::Int32, value : ::Int32)")
    straight = "  def straight(left : ::Int32, right : ::Int32) : ::Int32\n    left + right\n  end\n\n  def at("
    check_refusals({
      {replaced(source, "    @cells[index] = value\n", "    value = 3\n    @cells[index] = value\n"), "a method with a loop cannot assign its parameter"},
      {replaced(source, "puts(row.at(1, 2))", "puts(row.at(1, row.at(2, 3)))"), "Int32"},
      {replaced(source, "  def at(", straight).sub("row.at(1, 2)", "row.straight(1, 2)"), "method expression must be an exact supported binary Int32 operator"},
      {replaced(source, "puts(row.at(1, 2))", "result = 0\n::Thread.new { result = row.at(1, 2) }.join\nputs(result)"), "joined thread requires a private result local"},
    })
    ArrayMatrix.with_project(source.sub("index : ::Int32, value : ::Int32", "value : ::Int32, value : ::Int32").sub("@cells[index]", "@cells[value]")) do |_, project|
      expect_raises(Exception, "duplicate") do
        AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "array-fields-refusal")
      end
    end
  end

  # Pinned Crystal needs minutes for the longest array and crashes at 65536.
  # The object header takes four bytes of the 4096 that the frame can hold.
  { {1023, true}, {1024, false}, {32768, false} }.each do |length, stack|
    it "stores #{length} elements in the #{stack ? "frame" : "heap"}" do
      source = one_array(length, "@cells[index] = @cells[0 &- index] &+ index", "puts(row.at(#{length - 1}))\nputs(row.at(1))\nputs(row.at(1))\n")
      ArrayMatrix.check(source, "#{length - 1}\n#{length}\n#{length}\n", {"debug", "release"}, stack: stack, counted: true, oracle: length < 32768)
    end
  end

  it "refuses other array fields" do
    source = one_array(8, "@cells[index]", "puts(row.at(1))")
    make = "StaticArray(::Int32, 8).new(0)"
    initializer = "initializer body permits only a single direct self write, or fields of the form"
    check_refusals({
      {replaced(source, make, "StaticArray(::Int32, 8).new(1)"), initializer},
      {replaced(source, make, "StaticArray(::Int32, 8).new(0_i32)"), initializer},
      {replaced(source, make, "StaticArray(::Int32, 8).new 0"), initializer},
      {replaced(source, make, "StaticArray(::Int32, 0x8).new(0)"), initializer},
      {replaced(source, make, "StaticArray(::Int32, 32769).new(0)"), initializer},
      {replaced(source, make, "StaticArray(Int32, 8).new(0)"), initializer},
      {replaced(source, make, "StaticArray(::Int32, 8).new { 0 }"), initializer},
      {replaced(source, make, make + "\n    @count = 1"), initializer},
      {replaced(source, make, make + "\n    @cells = " + make), "DuplicateInstanceField"},
      {replaced(source, make, make + "\n    @self = self"), initializer},
    })
  end

  it "refuses other uses of an array field" do
    source = one_array(8, "@cells[index]", "puts(row.at(1))")
    read = "    @cells[index]\n"
    made = "  def made(index : ::Int32) : ::Int32\n    own = ::Row.new(1)\n    own.at(index)\n  end\n\n  def at("
    counted = replaced(replaced(source, "def initialize\n", "def initialize(@count : ::Int32)\n"), "  def at(", made).sub("= Row.new\n", "= Row.new(1)\n").sub("row.at(1)", "row.made(1)")
    unsupported = "a method with a loop supports only Int32 assignments"
    check_refusals({
      {replaced(source, read, "    @cells[index] += 1\n"), unsupported},
      {replaced(source, read, "    @cells[index]\n    @cells.size\n"), unsupported},
      {replaced(source, read, "    copy = @cells\n    copy[index]\n"), "a method with a loop uses only its locals and Int32 fields of its receiver"},
      {replaced(source, read, "    @cells[index]?\n    3\n"), "MethodRejected"},
      {replaced(source, read, "    @cells.unsafe_fetch(index)\n"), "MethodRejected"},
      {replaced(source, read, "    @cells.size\n"), "MethodRejected"},
      {counted, "a method cannot create an object with array fields yet"},
      {replaced(source, "puts(row.at(1))", "result = 0\n::Thread.new { result = row.at(1) }.join\nputs(result)"), "worker method limited to a field read and wrapping Int32 arithmetic"},
    })
  end

  # The relative name must mean the type of the standard library.
  it "refuses a program that gives StaticArray another meaning" do
    source = one_array(8, "@cells[index]", "puts(row.at(1))")
    inside = "module Other\n%s\n" + source.lines.first(9).join("\n") + "\nend\nrow = Other::Row.new\nputs(row.at(1))\n"
    name = "a program with array fields may name StaticArray only in them"
    body = "(T, N)\n    def initialize(@value : T)\n    end\n\n    def [](index : ::Int32) : ::Int32\n      5\n    end\n  end"
    check_refusals({
      {inside % "  struct StaticArray#{body}", name},
      {inside % "  class StaticArray#{body}", "only concrete nongeneric classes are admitted"},
      {inside % "  alias StaticArray = ::StaticArray", name},
      {inside % "  enum Kind\n    StaticArray\n  end", name},
    })
    {"", "::"}.each do |scope|
      check_refusals({ {"struct #{scope}StaticArray(T, N)\n  def extra : ::Int32\n    5\n  end\nend\n\n" + source, "source contributions to the prelude name StaticArray"} })
    end
  end
end
