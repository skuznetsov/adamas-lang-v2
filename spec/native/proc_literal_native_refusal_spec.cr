require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private PROC_LITERAL_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private PROC_LITERAL_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class ProcLiteralNativeWorkspace
  getter root : String

  @identity : File::Info?
  @owned : Bool

  def initialize
    @root = ""
    @identity = nil
    @owned = false
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-proc-native-#{Random::Secure.rand(UInt64).to_s(16)}")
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
    raise "could not reserve a private Proc-native workspace" unless @owned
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
    raise "Proc-native workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "Proc-native workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "Proc-native workspace identity changed" unless identity = @identity
    raise "Proc-native workspace identity changed" unless identity.same_file?(info)
  end
end

private def proc_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("proc-native-#{label}", "mem://proc-native/#{label}", "root"),
    source.to_slice
  )
end

private def proc_native_no_artifacts(workspace : ProcLiteralNativeWorkspace, output : String) : Nil
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
end

describe AdamasV2::NativeSliceCompiler do
  it "parses a Proc literal but refuses native lowering without output or staging" do
    workspace = ProcLiteralNativeWorkspace.new
    output = workspace.absolute("proc-output")
    begin
      source = "->(value : Int32) { value }\n"
      revision = proc_native_revision(source, "refusal")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      proc_literals = tree.nodes.select(&.kind.proc_literal?)
      proc_literals.size.should eq(1)
      literal = proc_literals.first
      tree.resolve(tree.root).ref.should eq(literal.ref)
      literal.span.validate_for!(revision)
      source_text = String.new(revision.bytes[literal.span.start_byte.to_i...literal.span.end_byte.to_i])
      source_text.should eq("->(value : Int32) { value }")
      File.exists?(output).should be_false
      File.symlink?(output).should be_false
      Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty

      lowering = AdamasV2::ScalarProgramLowerer.new(revision, tree, parse_result: parsed).lower
      lowering.success?.should be_false
      lowering.program.should be_nil
      lowering_diagnostic = lowering.diagnostic.not_nil!
      lowering_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      lowering_range = lowering_diagnostic.range.as(AdamasV2::SourceSpan)
      lowering_range.validate_for!(revision)
      lowering_range.start_byte.should eq(literal.span.start_byte)
      lowering_range.end_byte.should eq(literal.span.end_byte)

      result = AdamasV2::NativeSliceCompiler.new(PROC_LITERAL_NATIVE_MANIFEST).compile(
        revision,
        output,
        PROC_LITERAL_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      result.executable_path.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("syntax node is outside the scalar slice")
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.validate_for!(revision)
      range.start_byte.should eq(literal.span.start_byte)
      range.end_byte.should eq(literal.span.end_byte)
      proc_native_no_artifacts(workspace, output)
    ensure
      workspace.remove
    end
  end

  it "preserves ordinary Int32 scalar execution" do
    workspace = ProcLiteralNativeWorkspace.new
    output = workspace.absolute("int32-output")
    begin
      revision = proc_native_revision("42\n", "int32-control")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      result = AdamasV2::NativeSliceCompiler.new(PROC_LITERAL_NATIVE_MANIFEST).compile(
        revision,
        output,
        PROC_LITERAL_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_true, result.diagnostic.try(&.message)
      File.directory?(output).should be_true
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 42\n")
      stderr.to_s.should eq("")
      Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
    ensure
      workspace.remove
    end
  end
end
