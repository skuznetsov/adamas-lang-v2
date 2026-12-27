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

private REPEATED_INDEX_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-repeated-indices", "main.cr"))

private REPEATED_INDEX_OUTPUT = "3\n4\n-1\n2\n1\n2\n1\n2\n2\n2\n4\n2\n0\n2\n3\n1\n0\n0\n8\n4\n0\n8\n2\n"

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
  "maybe"   => {2, Tuple.new},
}

private def with_range_plan(source : String = INTEGER_RANGE_SOURCE, root : String = "main.cr", & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  RangeMatrix.with_project(source, root) do |_, project|
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "integer-ranges", root)
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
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
        found = AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!.additions
        proven, checked = ir.operations.select(&.kind.checked_add_int32?).partition { |operation| found.includes?(operation) }
        proven.map { |operation| operation_text(ir, operation) }.should eq(safe.to_a), name
        checked.map { |operation| operation_text(ir, operation) }.should eq(kept.to_a), name
      end
    end
  end

  it "keeps every check when a method exceeds the limit" do
    with_range_plan do |plan|
      ir = plan.method_irs.find! { |entry| entry.method.name == "nested" }
      needed = (0..100).find! { |limit| AdamasV2::NativeInstanceIntegerRanges.find(ir, limit) }
      needed.should be > 0
      AdamasV2::NativeInstanceIntegerRanges.find(ir, needed).not_nil!.additions.size.should eq(3)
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
        AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!.additions.size.should eq(safe), root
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
  end

  {"debug", "release"}.each do |mode|
    it "matches Crystal in #{mode} builds" do
      RangeMatrix.check(INTEGER_RANGE_SOURCE, INTEGER_RANGE_OUTPUT, {mode}, counted: true)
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
  {"lengths(5)", "moved(7)", "arm(8, 0)", "maybe(8, 0)", "rounds(0, 9)", "stored(0, 8)"}.each do |call|
    it "traps outside the array in #{call}" do
      source = REPEATED_INDEX_SOURCE.partition("table = Table.new\n")[0] + "table = Table.new\nputs(table.#{call})\n"
      RangeMatrix.check(source, nil, {"release"}, counted: true, error: "Index out of bounds", builds: RangeMatrix::BUILDS.first(1))
    end
  end
end
