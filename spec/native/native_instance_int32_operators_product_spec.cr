require "../support/native_instance_build_matrix"

private alias OperatorBridge = AdamasV2::SpecSupport::NativeInstanceBridge
private alias OperatorMatrix = AdamasV2::SpecSupport::NativeInstanceBuildMatrix
private OPERATOR_OUTPUT = "35\n44\n26\n44\n35\n1333\n1000\n479001600\n12\n-2147483648\n2147483647\n-2\n2147395600\n-2147483648\n2147483647\n-14\n-6\n-2147479015\n-2147483648\n-15\n-1301145010\n206675705\n4\n-3\n100\n-2147483644\n32\n16\n1\n-2147483647\n2147483647\n0\n69\n4199\n-1\n2147483647\n-2147483648\n"

private def operator_text : String
  File.read(File.join(__DIR__, "fixtures", "instance-int32-operators", "main.cr"))
end

private def with_call(call : String) : String
  operator_text.partition("calc = Calc.new(10)\n")[0] + "calc = Calc.new(10)\nputs(calc.#{call})\n"
end

describe "ProductCompiler Int32 operators in methods" do
  {"debug", "release"}.each do |mode|
    it "runs every comparison and product in #{mode} builds" do
      OperatorMatrix.check(operator_text, OPERATOR_OUTPUT, {mode}, counted: true)
    end
  end

  it "runs the same operators from Adamas source" do
    OperatorMatrix.check(operator_text, OPERATOR_OUTPUT, counted: true, root: "main.adm")
  end

  {
    "difference(-2147483648, 1)", "difference(2147483647, -1)", "difference(0, -2147483648)",
    "product(46341, 46341)", "product(65536, 32768)", "product(-2147483648, -1)",
    "factorial(13)", "mixed(1073741824)", "negated(-2147483648)", "prefixed(-2147483648, 0)",
  }.each do |call|
    it "traps in #{call}" do
      OperatorMatrix.check(with_call(call), nil, {"release"}, counted: true)
    end
  end

  it "refuses other operators" do
    supported = "an Int32 method supports only Int32 and Bool assignments"
    condition = "a condition in an Int32 method joins comparisons of two Int32 values"
    operand = "a Bool in an Int32 method stands only in a condition"
    {
      {"    x - y\n", "    +x\n", supported},
      {"    if x >= y\n", "    if x & y\n", condition},
      {"    if x >= y\n", "    if !x\n", condition},
      {"    if x >= y\n", "    if x > y || x\n", condition},
      {"    if x >= y\n", "    if x\n", condition},
      {"    if x >= y\n", "    if (x >= y) == 1\n", operand},
      {"    if x >= y\n", "    if x == nil\n", supported},
    }.each do |before, after, message|
      operator_text.scan(before).size.should eq(1), before
      OperatorMatrix.with_project(operator_text.sub(before, after)) do |_, project|
        OperatorBridge.run_pinned(project)[:success].should be_true, after
        expect_raises(Exception, message) do
          AdamasV2::SpecSupport::NativeInstanceProgram.build(project, "operator-refusal")
        end
      end
    end
  end
end
