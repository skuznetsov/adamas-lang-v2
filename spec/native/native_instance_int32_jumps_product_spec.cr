require "../support/native_instance_build_matrix"

private alias JumpMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private JUMP_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-int32-jumps", "main.cr"))
private JUMP_OUTPUT = "16\n7\n-1\n0\n14\n-16\n8409\n68015\n21\n5\n111\n0\n15\n-25\n1\n-1\n0\n200\n1\n18\n10\n5\n30\n10508\n132\n132\n1357\n1357\n13567\n13567\n56\n63\n56\n1000\n46340\n0\n105\n0\n14\n-4\n"

# A jump leaves its bounds to the code at its label only.
private BOUND_SOURCE = <<-CRYSTAL
  class Bounds
    def initialize
      @cells = StaticArray(::Int32, 8).new(0)
    end

    def early(x : ::Int32) : ::Int32
      return x - 1 if x > 100
      return x + 1 unless x > -5
      x + 2147483547
    end

    def leave(x : ::Int32) : ::Int32
      while x > 3
        x -= 4
        break if x < 100
      end
      x + 2147483548 > 0 ? x + 2147483549 : 0
    end

    def again(x : ::Int32) : ::Int32
      index = 0
      while index < 8
        index += 1
        next if index > x
        x += index
      end
      x + index
    end

    def inverse(x : ::Int32) : ::Int32
      until x <= 3
        x -= 4
      end
      x - 5
    end

    def forever(x : ::Int32) : ::Int32
      while true
        break if x > 50
        x += 10
      end
      x - 51 > 0 ? x + 1 : x - 2147483647
    end

    # Only one path to the end reads the element.
    def skipped(x : ::Int32) : ::Int32
      seen = 0
      while seen == 0
        break if x > 20
        seen = 1 + @cells[x]
      end
      x + 1
    end
  end

  bounds = Bounds.new
  CRYSTAL

# The checked operations that cannot overflow and the ones that keep their check.
private BOUNDS = {
  "early"   => { {"x - 1", "x + 1", "x + 2147483547"}, Tuple.new },
  "leave"   => { {"x -= 4", "x + 2147483548"}, {"x + 2147483549"} },
  "again"   => { {"index += 1"}, {"x += index", "x + index"} },
  "inverse" => { {"x -= 4"}, {"x - 5"} },
  "forever" => { {"x += 10", "x - 51", "x - 2147483647"}, {"x + 1"} },
  "skipped" => {Tuple.new, {"1 + @cells[x]", "x + 1"}},
}

private def jump_class(body : String) : String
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

describe "ProductCompiler 'return', 'break', 'next' and 'until' in Int32 methods" do
  {"debug", "release"}.each do |mode|
    it "leaves loops and methods where Crystal does in #{mode} builds" do
      JumpMatrix.check(JUMP_SOURCE, JUMP_OUTPUT, {mode}, counted: true)
    end
  end

  it "leaves loops and methods where Crystal does from Adamas source" do
    JumpMatrix.check(JUMP_SOURCE, JUMP_OUTPUT, counted: true, root: "main.adm")
  end

  it "finds exactly the operations that the remaining paths bound" do
    source = BOUND_SOURCE + "\n" + BOUNDS.keys.join { |name| "puts(bounds.#{name}(1))\n" }
    JumpMatrix.with_project(source) do |_, project|
      _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "int32-jumps")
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
      "early(2147483647)" => 2147483646, "early(101)" => 100, "early(100)" => 2147483647, "early(-4)" => 2147483543, "early(-2147483648)" => -2147483647,
      "leave(2147483646)" => 2147483647, "leave(102)" => 2147483647, "leave(-2147483648)" => 0, "again(1)" => 45, "again(-5)" => 3,
      "inverse(2147483647)" => -2, "inverse(-2147483643)" => -2147483648, "forever(-5)" => 56, "forever(41)" => -2147483596, "skipped(7)" => 8, "skipped(21)" => 22,
    }
    JumpMatrix.check(BOUND_SOURCE + "\n" + calls.keys.join { |call| "puts(bounds.#{call})\n" }, calls.values.join { |value| "#{value}\n" }, {"debug", "release"}, counted: true)
  end

  {
    {"leave(103)", "Arithmetic overflow"}, {"again(2147483647)", "Arithmetic overflow"}, {"inverse(-2147483644)", "Arithmetic overflow"},
    {"forever(2147483647)", "Arithmetic overflow"}, {"skipped(2147483647)", "Arithmetic overflow"}, {"skipped(8)", "Index out of bounds"},
  }.each do |call, error|
    it "traps in #{call}" do
      JumpMatrix.check(BOUND_SOURCE + "\nputs(bounds.#{call})\n", nil, {"debug", "release"}, error: error, counted: true)
    end
  end

  it "refuses other jumps" do
    supported = "an Int32 method supports only Int32 assignments"
    unassigned = "an Int32 method reads a local that some path does not assign"
    unreachable = "this statement never runs"
    body = "a 'break' or 'next' in an Int32 method belongs in the body of a loop"
    single = "a 'break' or 'next' in an Int32 method takes no value"
    result = "a 'return' in an Int32 method needs one Int32 value"
    {
      {"return x\n    y", unreachable, true},
      {"if x > 5\n      return x\n    else\n      return y\n    end\n    3", unreachable, true},
      {"while x > 1\n      break\n      x -= 1\n    end\n    x", unreachable, true},
      {"while x > 1\n      x -= 1\n      x > 3 ? next : break\n      y = 1\n    end\n    y", unreachable, true},
      {"z = x > 5 ? return x : return y\n    z", "a conditional value in an Int32 method needs an arm that gives a value", true},
      {"while x > 1\n      x -= 1\n      break x if x < y\n    end\n    x", single, true},
      {"while x > 1\n      x -= 1\n      next x if x < y\n    end\n    x", single, true},
      # The inner loop has this `break` in Crystal.
      {"while x > 1\n      x -= 1\n      while y > (x > 5 ? 1 : break)\n        y -= 1\n      end\n    end\n    y", body, true},
      {"while x > (y > 9 ? 1 : break)\n      x -= 1\n    end\n    x", body, false},
      {"break if x > 1\n    x", body, false},
      {"next\n    x", body, false},
      {"return if x > 1\n    x", result, false},
      {"x + (return 4)", supported, true},
      {"until false\n      break\n    end\n    x", "a condition in an Int32 method joins comparisons", true},
      {"while true\n      return y if x > 9\n      x += 1\n    end\n    x", unreachable, true},
      {"while true\n      x += 1000000000\n    end", "an Int32 method needs a path that ends with an Int32 value", false},
      {"while true\n      break\n    end", supported, false},
      {"while true\n      break if x > 5\n      z = x\n      x += 1\n    end\n    z", unassigned, false},
      {"if x > 50\n      while true\n        z = x\n      end\n    else\n      z = 3\n    end\n    z", unassigned, false},
      {"if x > 50\n      while true\n        return y if x > 60\n      end\n    else\n      z = 3\n    end\n    z", unassigned, false},
      {"while x > 1\n      z = x\n      break\n    end\n    z", unassigned, false},
      {"until x > 1 && (z = y) > 1\n      x += 1\n      y += 1\n      break if y > 90\n    end\n    z", unassigned, false},
      {"until x > 1 && (z = y) > 1\n      x += z\n    end\n    x", unassigned, false},
      {"if x > 5\n      z = 1\n    elsif y > 5\n      return y\n    end\n    z", unassigned, false},
    }.each do |text, message, accepted|
      JumpMatrix.with_project(jump_class(text)) do |_, project|
        AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)[:success].should eq(accepted), text
        begin
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "int32-jumps")
          fail "accepted #{text}"
        rescue error : Spec::AssertionFailed
          raise error
        rescue error
          error.message.to_s.should contain(message), text
        end
      end
    end
  end
end
