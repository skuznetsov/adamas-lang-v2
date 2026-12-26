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

private def with_range_plan(& : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  RangeMatrix.with_project(INTEGER_RANGE_SOURCE) do |_, project|
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "integer-ranges")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
end

private def addition_text(ir : AdamasV2::ProjectNativeInstanceMethodIR, operation : AdamasV2::ProjectNativeInstanceIROperation) : String
  span = ir.inventory.bridge.hir_snapshot.resolve(operation.source).span
  INTEGER_RANGE_SOURCE.byte_slice(span.start_byte, span.end_byte - span.start_byte)
end

describe AdamasV2::NativeInstanceIntegerRanges do
  it "finds exactly the additions that comparisons and accesses bound" do
    with_range_plan do |plan|
      INTEGER_RANGE_ADDITIONS.each do |name, (safe, kept)|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        found = AdamasV2::NativeInstanceIntegerRanges.additions_without_overflow(ir)
        proven, checked = ir.operations.select(&.kind.checked_add_int32?).partition { |operation| found.includes?(operation) }
        proven.map { |operation| addition_text(ir, operation) }.should eq(safe.to_a), name
        checked.map { |operation| addition_text(ir, operation) }.should eq(kept.to_a), name
      end
    end
  end

  it "keeps every check when a method exceeds the limit" do
    with_range_plan do |plan|
      ir = plan.method_irs.find! { |entry| entry.method.name == "nested" }
      needed = (0..100).find! { |limit| !AdamasV2::NativeInstanceIntegerRanges.additions_without_overflow(ir, limit).empty? }
      needed.should be > 0
      AdamasV2::NativeInstanceIntegerRanges.additions_without_overflow(ir, needed).size.should eq(3)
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
end
