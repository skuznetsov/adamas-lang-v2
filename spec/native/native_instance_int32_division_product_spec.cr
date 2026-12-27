require "../support/native_instance_build_matrix"

private alias DivisionMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private DIVISION_SOURCE = File.read(File.join(__DIR__, "fixtures", "instance-int32-division", "main.cr"))
private DIVISION_OUTPUT = "1\n-2\n-2\n1\n-2\n0\n-2147483648\n-2\n-1\n1\n-2147483647\n2\n1\n-1\n-2\n0\n0\n0\n2147483646\n-1\n0\n-366297557\n1997152668\n-1978747411\n17489075\n12\n12\n5\n46\n98\n96\n"

private BOUNDS_OUTPUT = "-6\n1431655763\n5\n2147483647\n1\n1\n-1\n-1\n-1\n1073741829\n-477218604\n2147483625\n2147483624\n"
private BOUNDS_SOURCE = <<-CRYSTAL
  class Bounds
    def initialize(@n : ::Int32)
    end

    def literal(x : ::Int32) : ::Int32
      (x // 3) &+ (x % -2) &+ (x % -1) &+ (x // -1)
    end

    def positive(x : ::Int32, y : ::Int32) : ::Int32
      if x >= 0
        if y > 0
          @n = (x // y) &+ (x % y)
        end
      end
      @n
    end

    # The first division proves that the divisor is not zero.
    def repeated(x : ::Int32, y : ::Int32) : ::Int32
      if x > -2147483648
        if y >= 0
          @n = (x // y) &+ (x % y)
        end
      end
      @n
    end

    # The bounds of each result allow the addition or do not.
    def results(x : ::Int32, y : ::Int32) : ::Int32
      if y > 0
        if y <= 10
          @n = (x % y) + 2147483638
          @n = @n &+ ((x % y) + 2147483639)
        end
      end
      @n = @n &+ (x // 2 + 1073741824) &+ (x // 2 + 1073741825)
      @n = @n &+ (x // -4 + 1610612735) &+ (x // -4 + 1610612736)
      if x >= 0
        @n = @n &+ (x % y + 1) &+ (x % y + 2)
      end
      @n &+ (x // y + 0) &+ (x // y + 1)
    end

    def never(x : ::Int32) : ::Int32
      if x > 2147483647
        y = x // x
        if y < 1
          y = x % y
          y = x // y
          y = 5 // (y - y)
        end
        @n = y
      end
      @n
    end
  end

  bounds = Bounds.new(9)
  puts(bounds.literal(7))
  puts(bounds.literal(-2147483647))
  puts(bounds.positive(17, 5))
  puts(bounds.positive(2147483647, 1))
  puts(bounds.positive(2147483647, 2147483647))
  puts(bounds.positive(-3, 5))
  puts(bounds.repeated(-17, 5))
  puts(bounds.repeated(-2147483647, 2147483647))
  puts(bounds.repeated(-2147483648, 0))
  puts(bounds.results(17, 5))
  puts(bounds.results(-2147483645, 9))
  puts(bounds.results(2147483645, 2147483647))
  puts(bounds.never(3))
  CRYSTAL

private def with_division(call : String) : String
  DIVISION_SOURCE.partition("divide = Divide.new(100)\n")[0] + "divide = Divide.new(100)\nputs(divide.#{call})\n"
end

private def with_division_plan(source : String, & : AdamasV2::ProjectNativeInstanceEmissionPlan ->) : Nil
  DivisionMatrix.with_project(source) do |_, project|
    _, program = AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "int32-division")
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    yield AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, facts)
  end
end

describe "ProductCompiler Int32 division in methods" do
  {"debug", "release"}.each do |mode|
    it "rounds toward the floor in #{mode} builds" do
      DivisionMatrix.check(DIVISION_SOURCE, DIVISION_OUTPUT, {mode}, counted: true)
    end
  end

  it "rounds the same way from Adamas source" do
    DivisionMatrix.check(DIVISION_SOURCE, DIVISION_OUTPUT, counted: true, root: "main.adm")
  end

  {
    {"quotient(1, 0)", "Division by 0"}, {"modulus(1, 0)", "Division by 0"},
    {"quotient(-2147483648, -1)", "Overflow: Int32::MIN / -1"}, {"mixed(0, 0)", "Division by 0"},
  }.each do |call, error|
    it "traps in #{call}" do
      DivisionMatrix.check(with_division(call), nil, {"debug", "release"}, error: error, counted: true)
    end
  end

  it "keeps the results where the bounds change the code" do
    DivisionMatrix.check(BOUNDS_SOURCE, BOUNDS_OUTPUT, {"debug", "release"}, counted: true)
  end

  {
    {"results(2147483647, 3)", "Arithmetic overflow"}, {"results(-2147483648, 3)", "Arithmetic overflow"},
    {"results(9, 10)", "Arithmetic overflow"}, {"repeated(5, 0)", "Division by 0"},
    {"literal(-2147483648)", "Overflow: Int32::MIN / -1"},
  }.each do |call, error|
    it "keeps the check that stops #{call}" do
      source = BOUNDS_SOURCE.partition("puts(")[0] + "puts(bounds.#{call})\n"
      DivisionMatrix.check(source, nil, {"debug", "release"}, error: error, counted: true)
    end
  end

  it "divides without checks and corrections where the bounds allow it" do
    expected = {
      "literal"  => { {"x // 3", "x % -2"}, Tuple.new },
      "positive" => { {"x // y", "x % y"}, {"x // y", "x % y"} },
      "repeated" => { {"x % y"}, Tuple.new },
    }
    additions = {"(x % y) + 2147483638", "x // 2 + 1073741824", "x // -4 + 1610612735", "x % y + 1", "x // y + 0"}
    with_division_plan(BOUNDS_SOURCE) do |plan|
      text = ->(ir : AdamasV2::ProjectNativeInstanceMethodIR, found : Set(AdamasV2::ProjectNativeInstanceIROperation), kinds : Array(AdamasV2::ProjectNativeInstanceIROperationKind)) do
        ir.operations.select { |operation| kinds.includes?(operation.kind) && found.includes?(operation) }.map do |operation|
          span = ir.inventory.bridge.hir_snapshot.resolve(operation.source).span
          BOUNDS_SOURCE.byte_slice(span.start_byte, span.end_byte - span.start_byte)
        end
      end
      divisions = [AdamasV2::ProjectNativeInstanceIROperationKind::FloorDivideInt32, AdamasV2::ProjectNativeInstanceIROperationKind::FloorModuloInt32]
      expected.each do |name, (safe, nonnegative)|
        ir = plan.method_irs.find! { |entry| entry.method.name == name }
        found = AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!
        text.call(ir, found.fitting, divisions).should eq(safe.to_a), name
        text.call(ir, found.nonnegative, divisions).should eq(nonnegative.to_a), name
      end
      ir = plan.method_irs.find! { |entry| entry.method.name == "results" }
      found = AdamasV2::NativeInstanceIntegerRanges.find(ir).not_nil!
      text.call(ir, found.fitting, [AdamasV2::ProjectNativeInstanceIROperationKind::CheckedAddInt32]).should eq(additions.to_a)
    end
  end
end
