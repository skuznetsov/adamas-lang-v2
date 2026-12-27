require "../support/native_instance_build_matrix"

private alias ConditionMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private CONDITION_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-int32-conditions", "main.cr"))
private CONDITION_OUTPUT = "1399371595\n2\n5\n0\n-1\n-1\n0\n1345621\n12345611\n1245611\n1245611\n12345611\n1\n0\n1\n0\n1\n0\n0\n0\n1\n0\n4\n1\n-1\n2\n-1\n11\n112\n112\n122\n84\n0\n"

# Each jump of a condition brings its own bounds to the arms.
private BOUND_SOURCE = <<-CRYSTAL
  class Bounds
    def initialize
      @cells = StaticArray(::Int32, 8).new(0)
    end

    def both(x : ::Int32, y : ::Int32) : ::Int32
      if x > 0 && x < 100
        x + 2147483548
      else
        x - 1
      end
    end

    def either(x : ::Int32, y : ::Int32) : ::Int32
      if x < -5 || x > 100
        x + 1
      else
        x + 2147483547
      end
    end

    def inverse(x : ::Int32, y : ::Int32) : ::Int32
      unless !(x > 5) || !(y >= 7 && y < 50)
        x - y
      else
        y - x
      end
    end

    # The right side runs only within the bounds of the left side.
    def right(x : ::Int32, y : ::Int32) : ::Int32
      x < 10 && x + 1 > y || x - 10 > y ? 1 : 0
    end

    def loop(x : ::Int32, y : ::Int32) : ::Int32
      while x > 3 && y < 9
        x -= 4
        y += 1
      end
      x - 5
    end

    # A jump skips the access, so its index has no bounds after the condition.
    def skipped(x : ::Int32, y : ::Int32) : ::Int32
      if y > 0 && @cells[x] == 0
        x + 1
      else
        x + 2
      end
    end
  end

  bounds = Bounds.new
  CRYSTAL

# The checked operations that cannot overflow and the ones that keep their check.
private BOUNDS = {
  "both"    => { {"x + 2147483548"}, {"x - 1"} },
  "either"  => { {"x + 2147483547"}, {"x + 1"} },
  "inverse" => { {"x - y"}, {"y - x"} },
  "right"   => { {"x + 1"}, {"x - 10"} },
  "loop"    => { {"x -= 4", "y += 1"}, {"x - 5"} },
  "skipped" => { {"x + 1"}, {"x + 2"} },
}

private def condition_class(body : String) : String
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

describe "ProductCompiler conditions with '&&', '||' and '!' in Int32 methods" do
  {"debug", "release"}.each do |mode|
    it "compares the same values in the same order in #{mode} builds" do
      ConditionMatrix.check(CONDITION_SOURCE, CONDITION_OUTPUT, {mode}, counted: true)
    end
  end

  it "compares the same values in the same order from Adamas source" do
    ConditionMatrix.check(CONDITION_SOURCE, CONDITION_OUTPUT, counted: true, root: "main.adm")
  end

  it "finds exactly the operations that the comparisons bound" do
    calls = BOUNDS.keys.join { |name| "puts(bounds.#{name}(1, 1))\n" }
    source = BOUND_SOURCE + "\n" + calls
    ConditionMatrix.with_project(source) do |_, project|
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "int32-conditions")
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
      plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
      BOUNDS.each do |name, (fitting, checked)|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        found = AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!.fitting
        operations = ir.operations.select { |entry| entry.kind.checked_add_int32? || entry.kind.checked_subtract_int32? }
        texts = operations.map do |entry|
          span = ir.inventory.bridge.hir_snapshot.resolve(entry.source).span
          {source.byte_slice(span.start_byte, span.end_byte - span.start_byte), found.includes?(entry)}
        end
        texts.select(&.[1]).map(&.[0]).should eq(fitting.to_a), name
        texts.reject(&.[1]).map(&.[0]).should eq(checked.to_a), name
      end
    end
  end

  it "keeps the results at the bounds" do
    calls = {
      "both(99, 0)" => 2147483647, "both(100, 0)" => 99, "both(0, 0)" => -1, "either(100, 0)" => 2147483647, "either(-5, 0)" => 2147483542,
      "either(-6, 0)" => -5, "inverse(2147483647, 49)" => 2147483598, "inverse(6, 6)" => 0, "right(9, 2147483647)" => 0, "right(2147483647, 2147483636)" => 1,
      "loop(2147483647, 0)" => 2147483606, "loop(4, 0)" => -5, "loop(4, 9)" => -1, "skipped(7, 1)" => 8, "skipped(2147483645, 0)" => 2147483647,
    }
    ConditionMatrix.check(BOUND_SOURCE + "\n" + calls.keys.join { |call| "puts(bounds.#{call})\n" }, calls.values.join { |value| "#{value}\n" }, {"debug", "release"}, counted: true)
  end

  {
    {"both(-2147483648, 0)", "Arithmetic overflow"}, {"either(2147483647, 0)", "Arithmetic overflow"},
    {"inverse(-2147483648, 1)", "Arithmetic overflow"}, {"loop(-2147483645, 0)", "Arithmetic overflow"}, {"right(-2147483648, 5)", "Arithmetic overflow"},
    {"skipped(2147483646, 0)", "Arithmetic overflow"}, {"skipped(8, 1)", "Index out of bounds"},
  }.each do |call, error|
    it "traps in #{call}" do
      ConditionMatrix.check(BOUND_SOURCE + "\nputs(bounds.#{call})\n", nil, {"debug", "release"}, error: error, counted: true)
    end
  end

  it "refuses other conditions" do
    condition = "a condition in an Int32 method joins comparisons of two Int32 values and calls that return a Bool with '&&', '||' and '!'"
    supported = "an Int32 method supports only Int32 assignments"
    unassigned = "an Int32 method reads a local that some path does not assign"
    {
      {"x && y > 1 ? 1 : 2", condition, true},
      {"x > 1 && y ? 1 : 2", condition, true},
      {"!x ? 1 : 2", condition, true},
      {"x > 1 || true ? 1 : 2", condition, true},
      {"x > 1 && (y > 1 ? true : false) ? 1 : 2", condition, true},
      {"1 < x < 9 ? 1 : 2", supported, true},
      {"z = x > 1 && y > 1\n    z ? 1 : 2", supported, true},
      {"x > 1 && (@n = 9)\n    @n", supported, true},
      {"x > 1 && y > 1", supported, false},
      {"!x > 1 ? 1 : 2", supported, false},
      {"x > 1 && (z = y) > 1 ? 0 : z", unassigned, false},
      {"x > 1 || (z = y) > 1 ? z : 0", unassigned, false},
      {"x > 1 || (z = y) > 1 ? 0 : z", unassigned, false},
      {"!(x > 1 && (z = y) > 1) ? z : 0", unassigned, false},
      {"while x > 1 && (z = y) > 1\n      x -= 1\n    end\n    z", unassigned, false},
      {"(x > 1 && (z = y) > 1) || (z = 3) > 1 ? z : 0", unassigned, true},
      # The right side assigns a local that only some earlier path assigns.
      {"z = 1 if x > 9\n    x > 1 && (z = y) > 1 ? z : 0", unassigned, false},
      {"(x > 9 || (z = y) > 1) && (z = x) > 1 ? z : 0", unassigned, false},
      # Crystal 1.21.1 accepts this and reads the local without a value.
      {"x > 1 && (x > 4 || (z = y) > 100) ? z : 0", unassigned, true},
    }.each do |body, message, accepted|
      ConditionMatrix.with_project(condition_class(body)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), body
        begin
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "int32-conditions")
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
