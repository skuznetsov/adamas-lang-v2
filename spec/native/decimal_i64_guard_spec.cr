require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private DECIMAL_I64_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private DECIMAL_I64_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class DecimalI64NativeWorkspace
  getter root : String

  @identity : File::Info?
  @owned : Bool

  def initialize
    @root = ""
    @identity = nil
    @owned = false
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-i64-native-#{Random::Secure.rand(UInt64).to_s(16)}")
      begin
        Dir.mkdir(candidate, 0o700)
      rescue File::AlreadyExistsError
        next
      end
      @root = candidate
      @identity = File.info(candidate, false)
      @owned = true
      break
    end
    raise "could not reserve a private decimal-i64 native workspace" unless @owned
    begin
      verify_identity!
    rescue error : Exception
      remove
      raise error
    end
  end

  def absolute(name : String) : String
    File.expand_path(name, @root)
  end

  def remove : Nil
    return unless @owned
    current = File.info?(@root, false)
    return unless current && current.directory? && !current.symlink?
    return unless identity = @identity
    return unless identity.same_file?(current)
    FileUtils.rm_rf(@root)
    @owned = false
    @identity = nil
  end

  private def verify_identity! : Nil
    info = File.info(@root, false)
    raise "decimal-i64 native workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "decimal-i64 native workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "decimal-i64 native workspace identity changed" unless identity = @identity
    raise "decimal-i64 native workspace identity changed" unless identity.same_file?(info)
  end
end

private def decimal_i64_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("decimal-i64-native-#{label}", "mem://decimal-i64-native/#{label}", "root"),
    source.to_slice
  )
end

private def decimal_i64_native_literal(tree : AdamasV2::SyntaxTree, spelling : String) : AdamasV2::SyntaxNode
  matches = tree.nodes.select do |node|
    node.kind.number_literal? && node.integer_literal.try(&.raw_spelling) == spelling
  end
  matches.size.should eq(1), "expected exactly one #{spelling} node"
  matches.first
end

private def decimal_i64_native_assert_refusal(
  diagnostic : AdamasV2::NativeDiagnostic,
  revision : AdamasV2::SourceRevision,
  literal : AdamasV2::SyntaxNode,
) : Nil
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  diagnostic.range.should be_a(AdamasV2::SourceSpan)
  range = diagnostic.range.as(AdamasV2::SourceSpan)
  range.validate_for!(revision)
  range.start_byte.should eq(literal.span.start_byte)
  range.end_byte.should eq(literal.span.end_byte)
  literal.span.validate_for!(revision)
end

private def decimal_i64_native_assert_program_refusal(
  source : String,
  label : String,
  spelling : String,
) : Nil
  revision = decimal_i64_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  literal = decimal_i64_native_literal(tree, spelling)

  lowered = AdamasV2::ScalarProgramLowerer.new(revision, tree, parse_result: parsed).lower
  lowered.success?.should be_false
  lowered.program.should be_nil
  decimal_i64_native_assert_refusal(lowered.diagnostic.not_nil!, revision, literal)
end

describe "decimal _i64 native guard" do
  it "refuses the decoded Int64 payload before ScalarLowerer can admit its Int32-sized value" do
    {
      {"zero", "0_i64"},
      {"positive-sign", "+1_i64"},
      {"negative-zero", "-0_i64"},
      {"minimum", "-9223372036854775808_i64"},
      {"maximum", "9223372036854775807_i64"},
      {"int32-sized-grouped", "65_536_i64"},
      {"minimum-grouped", "-9_223_372_036_854_775_808_i64"},
      {"maximum-grouped", "9_223_372_036_854_775_807_i64"},
    }.each do |label, spelling|
      revision = decimal_i64_native_revision("#{spelling}\n", label)
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      literal = decimal_i64_native_literal(tree, spelling)

      direct = AdamasV2::ScalarLowerer.new(revision).lower(tree)
      direct.success?.should be_false
      direct.tree.should be_nil
      decimal_i64_native_assert_refusal(direct.diagnostic.not_nil!, revision, literal)

      roots = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [literal.ref], literal.span)
      roots.success?.should be_false
      roots.tree.should be_nil
      decimal_i64_native_assert_refusal(roots.diagnostic.not_nil!, revision, literal)
    end
  end

  it "refuses _i64 at the ScalarProgramLowerer root and reached free-function and nominal-method bodies" do
    decimal_i64_native_assert_program_refusal("0_i64\n", "root", "0_i64")
    decimal_i64_native_assert_program_refusal(
      "use()\ndef use() : Int32\n  1_i64\nend\n",
      "reached-free-function",
      "1_i64"
    )
    decimal_i64_native_assert_program_refusal(
      "class DecimalI64NativeProbe\n  def self.answer : Int32\n    1_i64\n  end\nend\nDecimalI64NativeProbe.answer()\n",
      "nominal-method-body",
      "1_i64"
    )
  end

  it "refuses native compilation without publishing output or staging and preserves Int32 execution" do
    workspace = DecimalI64NativeWorkspace.new
    control_output = workspace.absolute("int32-output")
    begin
      {
        {"zero", "0_i64"},
        {"small-grouped", "65_536_i64"},
        {"minimum-grouped", "-9_223_372_036_854_775_808_i64"},
        {"maximum-grouped", "9_223_372_036_854_775_807_i64"},
      }.each do |label, spelling|
        rejected_output = workspace.absolute("#{label}-output")
        revision = decimal_i64_native_revision("#{spelling}\n", "compiler-refusal-#{label}")
        parsed = AdamasV2::Parser.new(revision).parse
        parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
        literal = decimal_i64_native_literal(parsed.tree.not_nil!, spelling)

        File.exists?(rejected_output).should be_false
        File.symlink?(rejected_output).should be_false
        result = AdamasV2::NativeSliceCompiler.new(DECIMAL_I64_NATIVE_MANIFEST).compile(
          revision,
          rejected_output,
          DECIMAL_I64_NATIVE_TARGET,
          "debug",
          true
        )
        result.success?.should be_false
        result.executable_path.should be_nil
        decimal_i64_native_assert_refusal(result.diagnostic.not_nil!, revision, literal)
        File.exists?(rejected_output).should be_false
        File.symlink?(rejected_output).should be_false
        Dir.glob(File.join(workspace.root, ".#{File.basename(rejected_output)}.adamas-native-*")).should be_empty
      end

      control_revision = decimal_i64_native_revision("42\n", "int32-control")
      control = AdamasV2::NativeSliceCompiler.new(DECIMAL_I64_NATIVE_MANIFEST).compile(
        control_revision,
        control_output,
        DECIMAL_I64_NATIVE_TARGET,
        "debug",
        true
      )
      control.success?.should be_true, control.diagnostic.try(&.message)
      File.directory?(control_output).should be_true
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(control.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 42\n")
      stderr.to_s.should eq("")
      Dir.glob(File.join(workspace.root, ".#{File.basename(control_output)}.adamas-native-*")).should be_empty
    ensure
      workspace.remove
    end
  end
end
