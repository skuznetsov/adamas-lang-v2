require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private BRACE_POSTFIX_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private BRACE_POSTFIX_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class BracePostfixNativeWorkspace
  getter root : String

  @identity : File::Info?
  @owned : Bool

  def initialize
    @root = ""
    @identity = nil
    @owned = false
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-brace-postfix-native-#{Random::Secure.rand(UInt64).to_s(16)}")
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
    raise "could not reserve a private brace-postfix native workspace" unless @owned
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
    raise "brace-postfix native workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "brace-postfix native workspace is not mode 0700" unless info.permissions.value == 0o700
    return unless identity = @identity
    raise "brace-postfix native workspace identity changed" unless identity.same_file?(info)
  end
end

private def brace_postfix_native_expect_unsupported!(source : String, label : String) : Nil
  workspace = BracePostfixNativeWorkspace.new
  output = workspace.absolute("output")
  begin
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("brace-postfix-native-#{label}", "mem://brace-postfix-native/#{label}", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.tree.should_not be_nil

    result = AdamasV2::NativeSliceCompiler.new(BRACE_POSTFIX_NATIVE_MANIFEST).compile(
      revision,
      output,
      BRACE_POSTFIX_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    File.symlink?(output).should be_false
    Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
  ensure
    workspace.remove
  end
end

describe "brace postfix native guard" do
  it "refuses a nominal brace-block Or before a scalar without publishing artifacts" do
    source = <<-CRYSTAL
      class BracePostfixNative
        def choose(value : Bool) : Bool
          value.try { |item| item } || false
        end
      end

      1
      CRYSTAL
    brace_postfix_native_expect_unsupported!(source, "or-initializer-before-scalar")
  end

  it "refuses a nominal assignment-RHS brace block before a scalar without publishing artifacts" do
    source = <<-CRYSTAL
      class AssignedBracePostfixNative
        def choose(value : Bool) : Bool
          selected = value.try { |item| item } || false
          selected
        end
      end

      1
      CRYSTAL
    brace_postfix_native_expect_unsupported!(source, "assigned-or-before-scalar")
  end
end
