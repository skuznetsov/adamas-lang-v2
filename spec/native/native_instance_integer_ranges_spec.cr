require "../support/native_instance_build_matrix"

private alias RangeBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias RangeMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private alias RangeMode = AdamasV2::NativeInstanceOptimizationMode
private INTEGER_RANGE_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-integer-ranges", "main.cr"))

private INTEGER_RANGE_OUTPUT = "-6\n0\n7\n3\n5\n-2147483646\n-217\n6\n6\n40\n41\n0\n2147483647\n2147483647\n-2147483647\n66\n7\n"

# The additions that cannot overflow and the ones that keep their check.
private INTEGER_RANGE_ADDITIONS = {
  "access"     => { {"index + index"}, {"@items[index] + (index + index)"} },
  "nested"     => { {"step + step", "place + step", "turn + 1"}, Tuple.new },
  "compared"   => { {"value + 1", "value + 2", "result + 1"}, {"limit + 1", "value + 2"} },
  "joined"     => { {"chosen + 2147483547"}, {"chosen + 2147483548"} },
  "one_arm"    => {Tuple.new, {"index + index"}},
  "skipped"    => {Tuple.new, {"index + index"}},
  "replaced"   => {Tuple.new, {"index + 1"}},
  "carried"    => { {"turn + 1"}, {"value + value"} },
  "after"      => { {"index + 1"}, {"index + extra"} },
  "difference" => {Tuple.new, {"index + 1"}},
  "wrapped"    => {Tuple.new, {"(index &+ 2147483647) + 1"}},
  "field"      => {Tuple.new, {"turn + 1", "@count + turn"}},
  "total"      => { {"index + 1"}, {"sum + @items[index]"} },
}

private RANGE_OPERATOR_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-range-operators", "main.cr"))

private RANGE_OPERATOR_OUTPUT = "-3\n-2147483645\n8\n-3\n1\n8\n1\n2147483645\n-2147483648\n2147483647\n1073741828\n-1610612706\n-1610612706\n46338\n0\n0\n-1\n-2147483648\n-2\n1073741822\n-10\n-34\n2147483607\n20\n"

# The checked operations that cannot overflow and the ones that keep their check.
private RANGE_OPERATORS = {
  "below"    => { {"x + 1", "limit - 1"}, {"limit + 1", "x - 1"} },
  "at_most"  => { {"limit + 1", "x - 1"}, {"x + 1", "limit - 1"} },
  "at_least" => { {"x + 1", "limit - 1"}, {"limit + 1", "x - 1"} },
  "equal"    => { {"x * 429496729"}, {"x * 2"} },
  "unequal"  => { {"x * 429496729"}, {"x + 2", "x * 429496730"} },
  "scaled"   => { {"x * 268435456", "x - 4", "x - 5", "(x - 4) * (x - 5)", "x - -2147483640", "x + x", "(x + x) + 2147483633", "x + x"},
               {"x * 268435457", "x - -2147483641", "(x + x) + 2147483634", "(x &+ 2147483647) - 1"} },
  "negative" => { {"x - y"}, {"x + y", "x * y"} },
  "down"     => { {"left - 1"}, {"left - 1"} },
  "wrapped"  => { {"(x &* 268435456) + 268435455"}, {"(x &* 268435456) + 268435456", "(x &* 1073741824) - 1"} },
  "masked"   => { {"low + 2147483642", "(low | high) + 2147483616", "(low ^ high) + 2147483616", "(low | 8) + -2147483648", "((low | 8) + -2147483648) - 8", "(low | 8) + -2147483648"},
               {"low + 2147483643", "(low | high) + 2147483617", "(low ^ high) + 2147483617", "((low | 8) + -2147483648) - 9"} },
  "signed" => { {"-x", "-x + 2147483641", "-x", "~x + 2147483640", "(x | 9) + 2147483632", "(x ^ 9) - 2147483632", "(x & -3) - 2147483640", "(x & -3) + 2147483644", "(x | -4) + -2147483642", "-2147483648 - (x | -4)"},
               {"-x + 2147483642", "~x + 2147483641", "(x | 9) + 2147483633", "(x ^ 9) - 2147483633", "(x & -3) - 2147483641", "(x & -3) + 2147483645", "(x | -4) + -2147483643", "-(x | y)"} },
}

private REPEATED_INDEX_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-repeated-indices", "main.cr"))

private REPEATED_INDEX_OUTPUT = "3\n4\n-1\n2\n1\n2\n1\n2\n2\n2\n4\n2\n0\n2\n3\n1\n0\n0\n8\n4\n0\n8\n2\n2\n7\n4\n"

# The number of accesses and the ones that follow an access at the same place.
private REPEATED_INDICES = {
  "set"     => {1, Tuple.new},
  "count"   => {6, {"@items[index]", "@marks[@items[index]] = @marks[@items[index]] &+ 1", "@items[index]", "@marks[@items[index]]"}},
  "lengths" => {3, {"@marks[index]"}},
  "stored"  => {5, {"@items[index]"}},
  "kept"    => {5, {"@items[index]", "@short[@items[index]]"}},
  "moved"   => {2, Tuple.new},
  "arm"     => {3, {"@items[index]"}},
  "arms"    => {4, {"@marks[index]", "@marks[index] = value", "@marks[index]"}},
  "rounds"  => {6, {"@items[index]", "@items[place] = turn"}},
  "renewed" => {4, {"@items[index]"}},
  "called"  => {4, {"@items[index]"}},
  "maybe"   => {2, Tuple.new},
}

private def with_range_plan(source : String = INTEGER_RANGE_SOURCE, root : String = "main.cr", & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  RangeMatrix.with_project(source, root) do |_, project|
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "integer-ranges", root)
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
end

private def checked_operations(ir : AdamasV2::ProjectNativeInstanceMethodIR) : Array(AdamasV2::ProjectNativeInstanceIROperation)
  ir.operations.select { |operation| operation.kind.checked_add_int32? || operation.kind.checked_subtract_int32? || operation.kind.checked_multiply_int32? }
end

private def operation_text(ir : AdamasV2::ProjectNativeInstanceMethodIR, operation : AdamasV2::ProjectNativeInstanceIROperation, source : String = INTEGER_RANGE_SOURCE) : String
  span = ir.inventory.bridge.hir_snapshot.resolve(operation.source).span
  source.byte_slice(span.start_byte, span.end_byte - span.start_byte)
end

describe AdamasV2::NativeInstanceIntegerRanges do
  it "finds exactly the additions that comparisons and accesses bound" do
    with_range_plan do |plan|
      INTEGER_RANGE_ADDITIONS.each do |name, (safe, kept)|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        found = AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!.fitting
        proven, checked = ir.operations.select(&.kind.checked_add_int32?).partition { |operation| found.includes?(operation) }
        proven.map { |operation| operation_text(ir, operation) }.should eq(safe.to_a), name
        checked.map { |operation| operation_text(ir, operation) }.should eq(kept.to_a), name
      end
    end
  end

  it "finds exactly the operations that each comparison bounds" do
    with_range_plan(RANGE_OPERATOR_SOURCE) do |plan|
      RANGE_OPERATORS.each do |name, (safe, kept)|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        found = AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!.fitting
        proven, checked = checked_operations(ir).partition { |operation| found.includes?(operation) }
        proven.map { |operation| operation_text(ir, operation, RANGE_OPERATOR_SOURCE) }.should eq(safe.to_a), name
        checked.map { |operation| operation_text(ir, operation, RANGE_OPERATOR_SOURCE) }.should eq(kept.to_a), name
      end
    end
  end

  it "keeps every check when a method exceeds the limit" do
    with_range_plan do |plan|
      ir = plan.method_irs.find! { |entry| entry.method.name == "nested" }
      needed = (0..100).find! { |limit| AdamasV2::NativeInstanceIntegerRanges.find(ir, limit) }
      needed.should be > 0
      AdamasV2::NativeInstanceIntegerRanges.find(ir, needed).not_nil!.fitting.size.should eq(3)
    end
  end

  it "bounds an index from below where none counts from the end" do
    source = <<-CRYSTAL
      class Table
        def initialize
          @items = StaticArray(::Int32, 8).new(0)
        end

        def lowest(index : ::Int32) : ::Int32
          @items[index] &+ (index + -2147483648)
        end
      end

      table = Table.new
      puts(table.lowest(3))
      CRYSTAL
    { {"main.cr", 0}, {"main.adm", 1} }.each do |root, safe|
      with_range_plan(source, root) do |plan|
        ir = plan.method_irs.find! { |entry| entry.method.name == "lowest" }
        AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!.fitting.size.should eq(safe), root
        emitted = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, RangeMode::ElideLocalOwnership)
        emitted.scan("icmp ult i32").size.should eq(2 - safe), root
      end
    end
  end

  it "removes checks only from optimized builds" do
    total = INTEGER_RANGE_ADDITIONS.sum { |_, (safe, kept)| safe.size + kept.size }
    removed = INTEGER_RANGE_ADDITIONS.sum { |_, (safe, _)| safe.size }
    with_range_plan do |plan|
      RangeMode.each do |mode|
        ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
        direct = mode.direct? || mode.empty_schedule?
        ir.scan("call { i32, i1 } @llvm.sadd.with.overflow.i32(").size.should eq(direct ? total : total - removed), mode.to_s
      end
    end

    total = RANGE_OPERATORS.sum { |_, (safe, kept)| safe.size + kept.size }
    removed = RANGE_OPERATORS.sum { |_, (safe, _)| safe.size }
    with_range_plan(RANGE_OPERATOR_SOURCE) do |plan|
      RangeMode.each do |mode|
        ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
        direct = mode.direct? || mode.empty_schedule?
        ir.scan(/call { i32, i1 } @llvm\.s(add|sub|mul)\.with\.overflow\.i32\(/).size.should eq(direct ? total : total - removed), mode.to_s
      end
    end
  end

  {"debug", "release"}.each do |mode|
    it "matches Crystal in #{mode} builds" do
      RangeMatrix.check(INTEGER_RANGE_SOURCE, INTEGER_RANGE_OUTPUT, {mode}, counted: true)
    end

    it "matches Crystal for each comparison in #{mode} builds" do
      RangeMatrix.check(RANGE_OPERATOR_SOURCE, RANGE_OPERATOR_OUTPUT, {mode}, counted: true)
    end
  end

  # Each last call overflows in an addition that keeps its check.
  {
    {"one_arm(1073741824, 0)"},
    {"skipped(1073741824, 0)"},
    {"after(1)"},
    {"difference(2147483647)"},
    {"wrapped(0)"},
    {"joined(0, 0)"},
    {"compared(2147483647, 2147483647)"},
    {"compared(2147483647, 2147483646)"},
    {"set(1, 2147483647)", "replaced(1)"},
    {"set(0, 2147483647)", "carried(2)"},
    {"set(0, 1)", "set(1, 2147483647)", "total(2)"},
    {"set(0, 1)", "field(2147483647)"},
  }.each do |calls|
    it "traps in #{calls.last}" do
      main = "table = Table.new\ncounter = Counter.new(5)\n"
      calls.each { |call| main += "puts(#{call.starts_with?("field") ? "counter" : "table"}.#{call})\n" }
      RangeMatrix.check(INTEGER_RANGE_SOURCE.partition("table = Table.new\n")[0] + main, nil, {"release"}, counted: true, builds: RangeMatrix::BUILDS.first(1))
    end
  end

  {
    "below(2147483647, 2147483647)", "below(-2147483648, -2147483648)",
    "at_most(2147483647, 2147483647)", "at_most(-2147483648, -2147483648)",
    "at_least(2147483647, 2147483647)", "at_least(-2147483648, -2147483648)",
    "equal(1073741824)", "unequal(2147483646)", "unequal(5)",
    "scaled(-8)", "scaled(7)",
    "negative(-2147483648, -1)", "negative(-46341, -46341)", "down(-2147483648)",
    "wrapped(7)", "wrapped(2)",
  }.each do |call|
    it "traps in #{call}" do
      source = RANGE_OPERATOR_SOURCE.partition("bounds = Bounds.new(0)\n")[0] + "bounds = Bounds.new(0)\nputs(bounds.#{call})\n"
      RangeMatrix.check(source, nil, {"release"}, counted: true, builds: RangeMatrix::BUILDS.first(1))
    end
  end

  it "bounds the operations of branches that never run" do
    bodies = {
      "sums"        => "if x > 2147483647\n      y = x\n#{"      y = y + y\n" * 40}    end",
      "products"    => "if x > 2147483647\n      y = x * x\n      y = y * y\n    end",
      "wrapped"     => "if x > 2147483647\n      y = x &* x\n      y = y &* y &* y\n    end",
      "differences" => "if x < -2147483648\n      y = x * x\n      y = 0 - y * y\n    end",
    }
    methods = bodies.map { |name, body| "  def #{name}(x : ::Int32) : ::Int32\n    y = 1\n    #{body}\n    y\n  end\n" }
    calls = bodies.keys.flat_map { |name| {"puts(dead.#{name}(2147483647))\n", "puts(dead.#{name}(-2147483648))\n"}.to_a }
    source = "class Dead\n  def initialize(@n : ::Int32)\n  end\n\n#{methods.join('\n')}end\n\ndead = Dead.new(1)\n#{calls.join}"
    RangeMatrix.check(source, "1\n" * 8, {"release"}, counted: true)
  end

  it "finds exactly the accesses that follow one at the same place" do
    with_range_plan(REPEATED_INDEX_SOURCE) do |plan|
      REPEATED_INDICES.each do |name, (count, repeated)|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        accesses = ir.operations.select { |operation| operation.kind.array_read? || operation.kind.array_write? }
        accesses.size.should eq(count), name
        positions = AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!.positions
        found = accesses.select { |access| positions.has_key?(access) }
        found.map { |access| operation_text(ir, access, REPEATED_INDEX_SOURCE) }.should eq(repeated.to_a), name
        # The first access keeps its check, so it is never a repeated one.
        positions.each_value { |first| positions.has_key?(first).should be_false, name }
      end
    end
  end

  it "checks a repeated index once in optimized builds" do
    total = REPEATED_INDICES.sum { |_, (count, _)| count }
    repeated = REPEATED_INDICES.sum { |_, (_, texts)| texts.size }
    with_range_plan(REPEATED_INDEX_SOURCE) do |plan|
      RangeMode.each do |mode|
        ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, mode)
        direct = mode.direct? || mode.empty_schedule?
        ir.scan("_inside = icmp ult i32").size.should eq(direct ? total : total - repeated), mode.to_s
        ir.scan("_element = getelementptr").size.should eq(total), mode.to_s
      end
    end
  end

  {"debug", "release"}.each do |mode|
    it "matches Crystal for repeated indices in #{mode} builds" do
      RangeMatrix.check(REPEATED_INDEX_SOURCE, REPEATED_INDEX_OUTPUT, {mode}, counted: true)
    end
  end

  # An earlier access does not cover the last one in these calls.
  {"lengths(5)", "moved(7)", "arm(8, 0)", "maybe(8, 0)", "rounds(0, 9)", "stored(0, 8)", "renewed(0, 8)", "called(0, 10)"}.each do |call|
    it "traps outside the array in #{call}" do
      source = REPEATED_INDEX_SOURCE.partition("table = Table.new\n")[0] + "table = Table.new\nputs(table.#{call})\n"
      RangeMatrix.check(source, nil, {"release"}, counted: true, error: "Index out of bounds", builds: RangeMatrix::BUILDS.first(1))
    end
  end
end
