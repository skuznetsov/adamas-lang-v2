require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private BARE_DECIMAL_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private BARE_DECIMAL_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class BareDecimalNativeWorkspace
  getter root : String

  @identity : File::Info?
  @owned : Bool

  def initialize
    @root = ""
    @identity = nil
    @owned = false
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-bare-decimal-native-#{Random::Secure.rand(UInt64).to_s(16)}")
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
    raise "could not reserve a private bare-decimal native workspace" unless @owned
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
    raise "bare-decimal native workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "bare-decimal native workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "bare-decimal native workspace identity changed" unless identity = @identity
    raise "bare-decimal native workspace identity changed" unless identity.same_file?(info)
  end
end

private def bare_decimal_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("bare-decimal-native-#{label}", "mem://bare-decimal-native/#{label}", "root"),
    source.to_slice
  )
end

private def bare_decimal_native_literal(tree : AdamasV2::SyntaxTree, spelling : String) : AdamasV2::SyntaxNode
  matches = tree.nodes.select do |node|
    node.kind.number_literal? && node.integer_literal.try(&.raw_spelling) == spelling
  end
  matches.size.should eq(1), "expected exactly one #{spelling} node"
  matches.first
end

private def bare_decimal_native_assert_refusal(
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

describe "bare decimal native guard" do
  it "emits exact grouped Int32 magnitudes and executes them with the native harness" do
    workspace = BareDecimalNativeWorkspace.new
    begin
      {
        {"grouped-small", "20_000", 20_000_i64},
        {"grouped-large", "2_000_000_000", 2_000_000_000_i64},
        {"grouped-minimum", "-2_147_483_648", -2_147_483_648_i64},
        {"int32-control", "42", 42_i64},
      }.each do |label, spelling, expected|
        revision = bare_decimal_native_revision("#{spelling}\n", label)
        parsed = AdamasV2::Parser.new(revision).parse
        parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
        literal = bare_decimal_native_literal(parsed.tree.not_nil!, spelling)
        literal.integer_literal.not_nil!.value.should eq(expected)

        output = workspace.absolute("#{label}-output")
        File.exists?(output).should be_false
        File.symlink?(output).should be_false
        result = AdamasV2::NativeSliceCompiler.new(BARE_DECIMAL_NATIVE_MANIFEST).compile(
          revision,
          output,
          BARE_DECIMAL_NATIVE_TARGET,
          "debug",
          true
        )
        result.success?.should be_true, result.diagnostic.try(&.message)
        result.diagnostic.should be_nil
        File.directory?(output).should be_true
        {"module.ll", "module.bc", "module.opt.bc", "module.o", "program"}.each do |name|
          File.file?(File.join(output, name)).should be_true
        end

        llvm = File.read(File.join(output, "module.ll"))
        exact_store = "store i32 #{expected}, ptr %out_int, align 4"
        llvm.lines.count(&.includes?(exact_store)).should eq(1)

        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
        status.success?.should be_true
        stdout.to_s.should eq("VALUE #{expected}\n")
        stderr.to_s.should eq("")
        Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
      end
    ensure
      workspace.remove
    end
  end

  it "refuses every other integer type before publishing output or staging" do
    workspace = BareDecimalNativeWorkspace.new
    begin
      {
        {"int32-successor", "2_147_483_648"},
        {"int64-maximum", "9_223_372_036_854_775_807"},
        {"int64-minimum", "-9_223_372_036_854_775_808"},
        {"uint64-inferred", "9_223_372_036_854_775_808"},
        {"uint8-suffix", "1u8"},
        {"int16-suffix", "-1_i16"},
        {"int32-suffix", "1i32"},
        {"int128-suffix", "1_i128"},
        {"binary", "0b11"},
        {"octal", "0o17"},
      }.each do |label, spelling|
        revision = bare_decimal_native_revision("#{spelling}\n", label)
        parsed = AdamasV2::Parser.new(revision).parse
        parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
        literal = bare_decimal_native_literal(parsed.tree.not_nil!, spelling)

        output = workspace.absolute("#{label}-output")
        File.exists?(output).should be_false
        File.symlink?(output).should be_false
        result = AdamasV2::NativeSliceCompiler.new(BARE_DECIMAL_NATIVE_MANIFEST).compile(
          revision,
          output,
          BARE_DECIMAL_NATIVE_TARGET,
          "debug",
          true
        )
        result.success?.should be_false
        result.executable_path.should be_nil
        bare_decimal_native_assert_refusal(result.diagnostic.not_nil!, revision, literal)
        File.exists?(output).should be_false
        File.symlink?(output).should be_false
        Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
      end
    ensure
      workspace.remove
    end
  end
end
