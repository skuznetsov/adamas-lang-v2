require "../support/native_instance_build_matrix"

private alias ShiftMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private SHIFT_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-int32-shifts", "main.cr"))
private SHIFT_OUTPUT = "-2147483648\n-48\n0\n-5\n0\n-4000\n-1\n0\n0\n-1073741824\n0\n2093804209\n1742797937\n1227791249\n956695420\n-2114951708\n-136\n-4\n1732584193\n-16777217\n32\n16\n270369\n99047982\n-43\n-1073741825\n"

private BOUNDS_OUTPUT = "70\n-1431655773\n-593332\n-2147483648\n1914182832\n-1591\n0\n0\n-511\n-3\n-33\n-32641\n-65025\n-257\n-3\n7\n-7\n-3\n2097151998\n"
private BOUNDS_SOURCE = <<-CRYSTAL
  class Bounds
    def initialize(@n : ::Int32)
    end

    def literal(x : ::Int32) : ::Int32
      (x << 3) &+ (x >> 31) &+ (x << 32) &+ (x >> -1)
    end

    def masked(x : ::Int32, y : ::Int32) : ::Int32
      (x << (y & 31)) &+ (x >> (y & 63)) &+ (x << (y & -2)) &+ (x >> y)
    end

    def compared(x : ::Int32, y : ::Int32) : ::Int32
      return @n if y < 0
      @n = x >> y
      return @n if y > 31
      (x << y) &+ (x >> y)
    end

    # In the methods below the bounds of the shift allow the first operation
    # but not the second.
    def signs(x : ::Int32) : ::Int32
      ((x >> 24) + 2147483520) &+ ((x >> 24) + 2147483521)
    end

    def scaled(x : ::Int32) : ::Int32
      (((x & 255) << 4) + 2147479567) &+ (((x & 255) << 4) + 2147479568)
    end

    def raised(x : ::Int32, y : ::Int32) : ::Int32
      (((x & 255) << (y & 7)) + 2147451007) &+ (((x & 255) << (y & 7)) + 2147451008)
    end

    def dropped(x : ::Int32, y : ::Int32) : ::Int32
      (((x & 255) >> (y & 63)) + 2147483392) &+ (((x & 255) >> (y & 63)) + 2147483393)
    end

    def lowered(x : ::Int32) : ::Int32
      ((((x & 255) - 300) << 2) - 2147482448) &+ ((((x & 255) - 300) << 2) - 2147482449)
    end

    # A count above 31 gives 0, which is above the other results.
    def cleared(x : ::Int32, y : ::Int32) : ::Int32
      ((((x & 255) - 300) >> (y & 63)) + 2147483647) &+ ((((x & 255) - 300) >> (y & 63)) + 2147483647 + 1)
    end

    def lost(x : ::Int32) : ::Int32
      ((x & 127) << 24) &+ (((x & 127) << 24) - 1) &+ (((x & 255) << 24) - 1)
    end
  end

  bounds = Bounds.new(9)
  puts(bounds.literal(7))
  puts(bounds.literal(-1431655766))
  puts(bounds.masked(-12345, 5))
  puts(bounds.masked(12345, 63))
  puts(bounds.masked(12345, -7))
  puts(bounds.compared(-99, 4))
  puts(bounds.compared(-99, 33))
  puts(bounds.compared(-99, -1))
  puts(bounds.signs(-2147483648))
  puts(bounds.signs(2130706431))
  puts(bounds.scaled(254))
  puts(bounds.raised(255, 6))
  puts(bounds.raised(-255, 7))
  puts(bounds.dropped(255, 1))
  puts(bounds.dropped(254, 0))
  puts(bounds.lowered(1))
  puts(bounds.cleared(255, 4))
  puts(bounds.cleared(0, 31))
  puts(bounds.lost(127))
  CRYSTAL

private def with_shift_plan(source : String, & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  ShiftMatrix.with_project(source) do |_, project|
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "int32-shifts")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
end

describe "ProductCompiler Int32 shifts in methods" do
  {"debug", "release"}.each do |mode|
    it "follows a negative and a large count in #{mode} builds" do
      ShiftMatrix.check(SHIFT_SOURCE, SHIFT_OUTPUT, {mode}, counted: true)
    end
  end

  it "shifts the same way from Adamas source" do
    ShiftMatrix.check(SHIFT_SOURCE, SHIFT_OUTPUT, counted: true, root: "main.adm")
  end

  {"left(1, -2147483648)", "right(0, -2147483648)", "compound(1, 2147483647)"}.each do |call|
    it "traps in #{call}" do
      source = SHIFT_SOURCE.partition("puts(")[0] + "puts(shift.#{call})\n"
      ShiftMatrix.check(source, nil, {"debug", "release"}, error: "Arithmetic overflow", counted: true)
    end
  end

  it "keeps the results where the bounds change the code" do
    ShiftMatrix.check(BOUNDS_SOURCE, BOUNDS_OUTPUT, {"debug", "release"}, counted: true)
  end

  {
    "signs(2147483647)", "scaled(-1)", "raised(255, 7)", "dropped(255, 0)", "lowered(0)", "cleared(5, 32)",
    "lost(128)", "masked(1, -2147483648)",
  }.each do |call|
    it "keeps the check that stops #{call}" do
      source = BOUNDS_SOURCE.partition("puts(")[0] + "puts(bounds.#{call})\n"
      ShiftMatrix.check(source, nil, {"debug", "release"}, error: "Arithmetic overflow", counted: true)
    end
  end

  it "shifts with one instruction where the bounds allow it" do
    expected = {
      "literal"  => { {"x << 3", "x >> 31", "x << 32", "x >> -1"}, {"x << 3", "x >> 31"} },
      "masked"   => { {"x << (y & 31)", "x >> (y & 63)"}, {"x << (y & 31)"} },
      "compared" => { {"x >> y", "x << y", "x >> y"}, {"x << y", "x >> y"} },
    }
    others = {
      "signs"   => {"(x >> 24) + 2147483520"},
      "scaled"  => {"((x & 255) << 4) + 2147479567"},
      "raised"  => {"((x & 255) << (y & 7)) + 2147451007"},
      "dropped" => {"((x & 255) >> (y & 63)) + 2147483392"},
      "lowered" => {"(x & 255) - 300", "(((x & 255) - 300) << 2) - 2147482448", "(x & 255) - 300"},
      "cleared" => {"(x & 255) - 300", "(((x & 255) - 300) >> (y & 63)) + 2147483647", "(x & 255) - 300", "(((x & 255) - 300) >> (y & 63)) + 2147483647"},
      "lost"    => {"((x & 127) << 24) - 1"},
    }
    with_shift_plan(BOUNDS_SOURCE) do |plan|
      text = ->(ir : AdamasV2::ProjectNativeInstanceMethodIR, found : Set(AdamasV2::ProjectNativeInstanceIROperation), kinds : Array(AdamasV2::ProjectNativeInstanceIROperationKind)) do
        ir.operations.select { |operation| kinds.includes?(operation.kind) && found.includes?(operation) }.map do |operation|
          span = ir.inventory.bridge.hir_snapshot.resolve(operation.source).span
          BOUNDS_SOURCE.byte_slice(span.start_byte, span.end_byte - span.start_byte)
        end
      end
      shifts = [AdamasV2::ProjectNativeInstanceIROperationKind::ShiftLeftInt32, AdamasV2::ProjectNativeInstanceIROperationKind::ShiftRightInt32]
      expected.each do |name, (safe, single)|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        found = AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!
        text.call(ir, found.fitting, shifts).should eq(safe.to_a), name
        text.call(ir, found.single, shifts).should eq(single.to_a), name
      end
      checked = [AdamasV2::ProjectNativeInstanceIROperationKind::CheckedAddInt32, AdamasV2::ProjectNativeInstanceIROperationKind::CheckedSubtractInt32]
      others.each do |name, safe|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        found = AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!
        text.call(ir, found.fitting, checked).should eq(safe.to_a), name
      end
    end
  end
end
