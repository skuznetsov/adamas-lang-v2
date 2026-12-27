require "../support/native_instance_build_matrix"

private alias AssignMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private ASSIGN_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-int32-assignments", "main.cr"))
private ASSIGN_OUTPUT = "8326\n944\n83\n83\n-2147483161\n-2147482655\n81573\n-2147483648\n-2147483639\n21\n6\n1198\n-1\n5\n1\n9\n1\n-1\n0\n4\n-2147483638\n1\n2\n4\n4707\n13516\n144\n155\n355\n111\n"

private TRAP_SOURCE = <<-CRYSTAL
  class Steps
    def initialize(@n : ::Int32)
    end

    def steps(x : ::Int32, y : ::Int32) : ::Int32
      x += 1
      y -= 1
      @n *= y
      x //= y
      x % (y > 3 ? y - 7 : 5)
    end

    # Only the arm that runs can trap.
    def arms(x : ::Int32) : ::Int32
      x > 10 ? x + 2147483640 : x < 0 ? x - 2147483647 : x // x
    end

    # The bounds of both arms allow the first addition but not the second.
    def bounds(x : ::Int32) : ::Int32
      kept = x > 100 ? 100 : x < 0 ? 0 : x
      kept += 2147483547
      @n = kept
      kept += x > 100 ? 1 : 0
      kept
    end

    # In the loop a parameter has more values than its first one.
    def grown(x : ::Int32) : ::Int32
      times = 3
      if x < 1000000000
        while times > 0
          x += 1000000000
          times -= 1
        end
      end
      x
    end
  end

  steps = Steps.new(1000)
  CRYSTAL

private CELLS_SOURCE = <<-CRYSTAL
  class Cells
    def initialize
      @cells = StaticArray(::Int32, 4).new(0)
    end

    def add(index : ::Int32, value : ::Int32) : ::Int32
      @cells[index] += value
    end

    def wrap(index : ::Int32, value : ::Int32) : ::Int32
      @cells[index] &+= value
    end
  end

  cells = Cells.new
  CRYSTAL

private def with_assign_plan(source : String, & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  AssignMatrix.with_project(source) do |_, project|
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "int32-assignments")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
end

private def pick_class(body : String) : String
  <<-CRYSTAL
  class Pick
    def initialize(@n : ::Int32, @other : ::Int32)
    end

    def pick(x : ::Int32, y : ::Int32) : ::Int32
      #{body}
    end
  end

  pick = Pick.new(3, 4)
  puts(pick.pick(7, 5))
  CRYSTAL
end

describe "ProductCompiler assignments and conditional values in Int32 methods" do
  {"debug", "release"}.each do |mode|
    it "stores and chooses the same values in #{mode} builds" do
      AssignMatrix.check(ASSIGN_SOURCE, ASSIGN_OUTPUT, {mode}, counted: true)
    end
  end

  it "stores and chooses the same values from Adamas source" do
    AssignMatrix.check(ASSIGN_SOURCE.gsub("@cells[-1]", "@cells[7]"), ASSIGN_OUTPUT, counted: true, root: "main.adm")
  end

  it "keeps the results where the bounds change the code" do
    calls = {"steps(5, 6)", "arms(7)", "arms(-1)", "bounds(100)", "bounds(-3)", "grown(-2000000000)", "grown(1000000000)"}
    text = calls.map { |call| "puts(steps.#{call})\n" }.join
    AssignMatrix.check(TRAP_SOURCE + "\n" + text, "-1\n1\n-2147483648\n2147483647\n2147483547\n1000000000\n1000000000\n", {"debug", "release"}, counted: true)
  end

  {
    {"steps(2147483647, 9)", "Arithmetic overflow"}, {"steps(1, -2147483648)", "Arithmetic overflow"},
    {"steps(1, 2147483647)", "Arithmetic overflow"}, {"steps(1, 1)", "Division by 0"},
    {"steps(1, 8)", "Division by 0"}, {"arms(11)", "Arithmetic overflow"},
    {"arms(-2)", "Arithmetic overflow"}, {"arms(0)", "Division by 0"},
    {"bounds(101)", "Arithmetic overflow"}, {"grown(0)", "Arithmetic overflow"},
  }.each do |call, error|
    it "traps in #{call}" do
      AssignMatrix.check(TRAP_SOURCE + "\nputs(steps.#{call})\n", nil, {"debug", "release"}, error: error, counted: true)
    end
  end

  it "checks the index and the sum of a compound assignment to an element" do
    AssignMatrix.check(CELLS_SOURCE + "\nputs(cells.add(3, 2147483647))\nputs(cells.wrap(3, 2))\nputs(cells.wrap(-1, 3))\nputs(cells.add(-4, -7))\n", "2147483647\n-2147483647\n-2147483644\n-7\n", {"debug", "release"}, counted: true)
    { {"add(4, 0)", "Index out of bounds"}, {"wrap(-5, 0)", "Index out of bounds"}, {"add(1, 1)", "Arithmetic overflow"} }.each do |call, error|
      AssignMatrix.check(CELLS_SOURCE + "\nputs(cells.wrap(1, 2147483647))\nputs(cells.#{call})\n", nil, {"release"}, error: error, counted: true)
    end
  end

  it "adds without a check where every arm allows it" do
    with_assign_plan(TRAP_SOURCE + "\nputs(steps.bounds(1))\nputs(steps.grown(1))\nputs(steps.arms(1))\n") do |plan|
      { {"bounds", ["kept += 2147483547"]}, {"grown", ["times -= 1"]}, {"arms", [] of String} }.each do |name, expected|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        found = AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!
        fitting = ir.operations.select { |operation| found.fitting.includes?(operation) && operation.core_binding }
        fitting.map do |operation|
          span = ir.inventory.bridge.hir_snapshot.resolve(operation.source).span
          TRAP_SOURCE.byte_slice(span.start_byte, span.end_byte - span.start_byte)
        end.should eq(expected), name
      end
    end
  end

  # Each body with its results for (7, 5) and (-5, 7).
  it "accepts these forms" do
    forms = {
      {"x+=1\n    x-=y\n    x &+=\n      2\n    x", 5, -9},
      {"x += y += 1\n    x &* 100 &+ y", 1306, 308},
      {"x += (x += 1) + (x += 1)", 24, -12},
      {"x += x > 3 ? (x = 1) : 2", 8, -3},
      {"@n = @other = x\n    @n &* 10 &+ @other", 77, -55},
      {"x &*= 2", 14, -10},
      {"@other = 5\n    @other -= x > y ? 1 : 2", 4, 3},
      {"x = y if x > y\n    x", 5, -5},
      {"if x > y\n      x = y\n    else\n      y = x\n    end\n    x &* 100 &+ y", 505, -505},
      {"while x > 0\n      x -= y\n    end\n    x", -3, -5},
      {"(x > y ? x : y) &* 10 &+ (x > y ? y : x)", 75, 65},
      {"x > y ? (z = 1) : (z = 2)\n    z", 1, 2},
      {"z = unless x > y\n      1\n    else\n      2\n    end\n    z", 2, 1},
      {"z = 1\n    z = 2 unless x > y\n    z", 1, 2},
      {"if x > y\n      while x > 0\n        x -= 3\n      end\n      x\n    else\n      @n = y\n    end", -2, 7},
      {"if (z = x &- y) > 0\n      z\n    else\n      z &- 100\n    end", 2, -112},
      {"while (x > 0 ? x : 0) > (y > 0 ? 1 : 2)\n      x -= 1\n    end\n    x", 1, -5},
      {"x if x > y\n    y", 5, 7},
      {"x * (x + y - (x > y ? x : y)) - y", 30, 18},
      {"(x > y ? 1 : 2) > 1 ? 3 : 4", 4, 3},
      {"z = 5\n    while z > 0\n      z -= x > z ? 2 : 1\n    end\n    z", -1, 0},
    }
    methods = forms.map_with_index { |form, index| "  def form#{index}(x : ::Int32, y : ::Int32) : ::Int32\n    #{form[0]}\n  end\n\n" }.join
    calls = forms.map_with_index { |_, index| "puts(pick.form#{index}(7, 5))\nputs(pick.form#{index}(-5, 7))\n" }.join
    source = "class Pick\n  def initialize(@n : ::Int32, @other : ::Int32)\n  end\n\n#{methods}end\n\npick = Pick.new(3, 4)\n#{calls}"
    AssignMatrix.check(source, forms.join { |form| "#{form[1]}\n#{form[2]}\n" }, {"debug", "release"}, counted: true)
  end

  it "refuses other assignments and conditional values" do
    supported = "an Int32 method supports only Int32 assignments"
    no_value = "each arm of a conditional value in an Int32 method needs an Int32 value"
    useless = "an assignment of a variable to itself has no effect"
    unassigned = "an Int32 method reads a local that some path does not assign"
    {
      {"x &&= 1\n    x", supported, true},
      {"x <<= 1\n    x", supported, true},
      {"x **= 2\n    x", "", true},
      {"x ||= 2\n    x", supported, true},
      {"x, y = y, x\n    x", supported, true},
      {"x > y ? x : nil\n    y", "", true},
      {"z = (x if x > y)\n    y", no_value, true},
      {"z = if x > y\n      1\n    else\n    end\n    y", no_value, true},
      {"if x > y\n      1\n    end", no_value, false},
      {"unless x > y\n      1\n    end", no_value, false},
      {"z += 1\n    z", "compound assignment requires an existing local variable", false},
      {"x > y ? (z = 1) : 2\n    z", unassigned, false},
      {"(x > 0 ? (z = 1) : (w = 2)) &+ z", unassigned, false},
      {"while x > 5\n      z = 1\n      x -= 1\n    end\n    z += 1", unassigned, false},
      {"z = while x > 0\n      x -= 1\n    end\n    x", supported, true},
      {"x = x\n    x", useless, false},
      {"@n = ((@n))\n    x", useless, false},
      {"x ? 1 : 2", "a condition in an Int32 method joins comparisons of two Int32 values", true},
      {"@m += 1", "an Int32 method uses only its locals and Int32 fields of its receiver", false},
    }.each do |body, message, accepted|
      AssignMatrix.with_project(pick_class(body)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), body
        begin
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "int32-assignments")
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
