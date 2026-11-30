require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private NOMINAL_GUARD_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private NOMINAL_GUARD_TARGET   = "aarch64-apple-darwin25.6.0"

private def nominal_guard_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nominal-declaration-guard", "mem://nominal-declaration-guard/#{label}", "root"),
    source.to_slice
  )
end

private def nominal_guard_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-nominal-guard-#{Process.pid}-#{label}"
  )
end

private def assert_nominal_guard(source : String, label : String) : Nil
  output = nominal_guard_output(label)
  FileUtils.rm_rf(output)
  revision = nominal_guard_revision(source, label)
  AdamasV2::Parser.new(revision).parse.status.should eq(AdamasV2::ParseStatus::Complete)

  result = AdamasV2::NativeSliceCompiler.new(NOMINAL_GUARD_MANIFEST).compile(
    revision, output, NOMINAL_GUARD_TARGET, "debug", true
  )
  result.success?.should be_false
  result.executable_path.should be_nil
  result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  File.exists?(output).should be_false
  Dir.glob(
    File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")
  ).should be_empty
ensure
  FileUtils.rm_rf(output) if output
end

describe AdamasV2::NativeSliceCompiler do
  it "fails closed on a standalone nominal declaration without publishing artifacts" do
    assert_nominal_guard("module A\nend\n", "standalone-module")
  end

  it "does not silently skip a nominal declaration before a scalar expression" do
    assert_nominal_guard("module A\nend\n7", "module-before-scalar")
  end

  it "does not silently skip a nominal constant arithmetic initializer before a scalar expression" do
    source = <<-CR
      class ConstantRhsReuseGuardProbe
        CHUNK = 8 * 1024
      end
      1
      CR
    assert_nominal_guard(source, "constant-arithmetic-before-scalar")
  end

  it "does not silently skip a nominal constant call initializer before a scalar expression" do
    source = <<-CR
      class CallRhsReuseGuardProbe
        VALUE = side_effect()
      end
      1
      CR
    assert_nominal_guard(source, "constant-call-before-scalar")
  end

  it "does not silently skip a nominal constant call-block initializer before a scalar expression" do
    source = <<-CR
      class CallBlockRhsReuseGuardProbe
        private DECODE_TABLE = Array(UInt8).new(size: 256) do |i|
          i
        end
      end
      1
      CR
    assert_nominal_guard(source, "constant-call-block-before-scalar")
  end

  it "fails closed on a standalone ClassVariable read without publishing artifacts" do
    assert_nominal_guard("@@value\n", "standalone-class-variable")
  end

  it "fails closed on a nominal ClassVariable initializer without publishing artifacts" do
    assert_nominal_guard("class A\n  @@value = 1\nend\n", "class-variable-initializer")
  end

  it "fails closed on a nominal ClassVariable compound assignment without publishing artifacts" do
    assert_nominal_guard("class A\n  @@value += 1_u64\nend\n", "class-variable-opassign")
  end

  it "fails closed on a nominal operator method with a Self parameter without publishing artifacts" do
    source = <<-CR
      class OperatorMethodNativeGuardProbe
        def ==(other : self) : Bool
          true
        end
      end
      CR
    assert_nominal_guard(source, "operator-method-self-parameter")
  end
end
