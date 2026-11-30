require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private ASSIGNMENT_RHS_IF_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private ASSIGNMENT_RHS_IF_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class AssignmentRhsIfNativeWorkspace
  getter root : String

  @identity : File::Info?
  @owned : Bool

  def initialize
    @root = ""
    @identity = nil
    @owned = false
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-rhs-if-native-#{Random::Secure.rand(UInt64).to_s(16)}")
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
    raise "could not reserve a private assignment-RHS-If native workspace" unless @owned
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
    raise "assignment-RHS-If native workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "assignment-RHS-If native workspace is not mode 0700" unless info.permissions.value == 0o700
    return unless identity = @identity
    raise "assignment-RHS-If native workspace identity changed" unless identity.same_file?(info)
  end
end

private def assignment_rhs_if_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("assignment-rhs-if-native-#{label}", "mem://assignment-rhs-if-native/#{label}", "root"),
    source.to_slice
  )
end

private def assignment_rhs_if_native_expect_unsupported!(source : String, label : String) : Nil
  workspace = AssignmentRhsIfNativeWorkspace.new
  output = workspace.absolute("output")
  begin
    revision = assignment_rhs_if_native_revision(source, label)
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.tree.should_not be_nil

    result = AdamasV2::NativeSliceCompiler.new(ASSIGNMENT_RHS_IF_NATIVE_MANIFEST).compile(
      revision,
      output,
      ASSIGNMENT_RHS_IF_NATIVE_TARGET,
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

describe "assignment RHS prefix If native refusal boundary" do
  it "refuses a generic-signature initializer followed by a scalar expression without publishing artifacts" do
    source = <<-CRYSTAL
      class GenericAssignmentInitializer
        def self.choose(flag : Bool, files : Array(Int32)) : Array(Int32)
          refs = if flag
            files
          else
            [] of Int32
          end
          refs
        end
      end

      GenericAssignmentInitializer.choose(true, [] of Int32)
      1
      CRYSTAL
    assignment_rhs_if_native_expect_unsupported!(source, "generic-signature-followed-by-scalar")
  end

  it "refuses a callback-body assignment initializer followed by a scalar without publishing artifacts" do
    source = <<-CRYSTAL
      class CallbackAssignmentInitializer
        def self.each_value(items : Array(Int32), flag : Bool) : Int32
          items.each do |item|
            selected = if flag
              item
            else
              0
            end
          end
          0
        end
      end

      CallbackAssignmentInitializer.each_value([] of Int32, true)
      1
      CRYSTAL
    assignment_rhs_if_native_expect_unsupported!(source, "callback-initializer-followed-by-scalar")
  end

  it "refuses a direct Proc body statement followed by a scalar without publishing artifacts" do
    source = <<-CRYSTAL
      ->(flag : Bool) {
        selected = if flag
          1
        else
          2
        end
        selected
      }

      1
      CRYSTAL
    assignment_rhs_if_native_expect_unsupported!(source, "proc-initializer-followed-by-scalar")
  end
end
