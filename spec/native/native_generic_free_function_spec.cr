require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private NATIVE_GENERIC_FREE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private NATIVE_GENERIC_FREE_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET
private NATIVE_GENERIC_FREE_CONFIG   = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment

private def native_generic_free_parsed(
  scratch : String,
  label : String,
  source : String,
) : AdamasV2::ParsedSourceSnapshot
  project_root = File.join(scratch, "project")
  FileUtils.mkdir_p(project_root)
  File.write(File.join(project_root, "main.cr"), source)

  provider = AdamasV2::FileSourceProvider.new(
    project_root: project_root,
    workspace_id: "native-generic-free-#{label}",
    resolution_root_id: "native-generic-free-#{label}-root",
  )
  session = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    pinned_configuration: NATIVE_GENERIC_FREE_CONFIG,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 4,
      max_require_edges: 4,
      max_dependency_depth: 2,
      max_file_bytes: 16_384_i64,
      max_aggregate_bytes: 32_768_i64,
      parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256),
    ),
  )
  parsed = session.run(root_path: File.join(project_root, "main.cr"), target: NATIVE_GENERIC_FREE_TARGET)
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  parsed.diagnostic_count.should eq(0)
  parsed.parses.size.should eq(1)
  parsed.parses.each_value do |result|
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  end
  parsed
end

private def native_generic_free_expect_value(
  source : String,
  label : String,
  expected : String,
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-generic-free-#{label}") do |scratch|
    parsed = native_generic_free_parsed(scratch, label, source)
    {"debug", "release"}.each do |profile|
      output = File.join(scratch, "native-output-#{profile}")
      result = AdamasV2::NativeSliceCompiler.new(
        NATIVE_GENERIC_FREE_MANIFEST,
        NATIVE_GENERIC_FREE_CONFIG,
      ).compile(parsed, output, NATIVE_GENERIC_FREE_TARGET, profile, true)
      result.success?.should be_true, "#{profile}: #{result.diagnostic.try(&.message)}"
      result.diagnostic.should be_nil

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(result.executable_path.not_nil!, [] of String, output: stdout, error: stderr)
      status.success?.should be_true
      stdout.to_s.should eq(expected)
      stderr.to_s.should eq("")
    end
  end
end

private def native_generic_free_expect_refusal(
  source : String,
  label : String,
  expected_diagnostic : String? = nil,
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-generic-refusal-#{label}") do |scratch|
    parsed = native_generic_free_parsed(scratch, label, source)
    output = File.join(scratch, "native-output")
    result = AdamasV2::NativeSliceCompiler.new(
      NATIVE_GENERIC_FREE_MANIFEST,
      NATIVE_GENERIC_FREE_CONFIG,
    ).compile(parsed, output, NATIVE_GENERIC_FREE_TARGET, "debug", true)
    result.success?.should be_false, "#{label} must fail closed"
    result.executable_path.should be_nil
    result.diagnostic.should_not be_nil
    if expected = expected_diagnostic
      result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      result.diagnostic.not_nil!.message.should eq(expected)
    end
    File.exists?(output).should be_false
    File.symlink?(output).should be_false
    Dir.glob(File.join(scratch, ".native-output.adamas-native-#{Process.pid}-*")).should be_empty
  end
end

describe "NativeSlice generic free-function integration" do
  it "compiles a root free forall identity for an Int32 argument" do
    native_generic_free_expect_value(<<-CRYSTAL, "generic-int32", "VALUE 7\n")
      def identity(value : T) : T forall T
        value
      end

      identity(7_i32)
      CRYSTAL
  end

  it "keeps an ordinary explicitly typed Int32 identity as a control" do
    native_generic_free_expect_value(<<-CRYSTAL, "typed-int32-control", "VALUE 7\n")
      def identity(value : Int32) : Int32
        value
      end

      identity(7_i32)
      CRYSTAL
  end

  it "uses distinct Bool and Int32 specializations of the same generic function" do
    definitions = <<-CRYSTAL
      def identity(value : T) : T forall T
        value
      end

      def choose(flag : T, value : U) : U forall T, U
        if flag
          value
        else
          0_i32
        end
      end
      CRYSTAL

    { {"true", "VALUE 7\n"}, {"false", "VALUE 0\n"} }.each do |flag, expected|
      source = "#{definitions}\nchoose(identity(#{flag}), identity(7_i32))"
      native_generic_free_expect_value(source, "generic-bool-int32-#{flag}", expected)
    end
  end

  it "executes generic calls in both arms of a root runtime If" do
    definition = <<-CRYSTAL
      def identity(value : T) : T forall T
        value
      end
      CRYSTAL

    { {"true", "VALUE 7\n"}, {"false", "VALUE 0\n"} }.each do |flag, expected|
      source = <<-CRYSTAL
        #{definition}
        if identity(#{flag})
          identity(7_i32)
        else
          identity(0_i32)
        end
        CRYSTAL
      native_generic_free_expect_value(source, "generic-root-if-#{flag}", expected)
    end
  end

  it "binds multiple forall variables in formal order" do
    native_generic_free_expect_value(<<-CRYSTAL, "generic-bool-int32-formal-order", "VALUE 7\n")
      def choose(flag : T, value : U) : U forall T, U
        value
      end

      choose(true, 7_i32)
      CRYSTAL
  end

  it "refuses a repeated forall binding mismatch before publishing output" do
    native_generic_free_expect_refusal(<<-CRYSTAL, "repeated-binding-mismatch")
      def same(left : T, right : T) : T forall T
        left
      end

      same(1_i32, true)
      CRYSTAL
  end

  it "refuses a viable competing signature outside the admitted native profile" do
    native_generic_free_expect_refusal(<<-CRYSTAL, "unsupported-viable-competing-signature")
      def identity(value : T) : T forall T
        value
      end

      def identity(value : Int32) : Float64
        1.0
      end

      identity(7_i32)
      CRYSTAL
  end

  it "refuses a pinned prelude macro before selecting a same-name generic function" do
    source = <<-CRYSTAL
      def record(value : T) : T forall T
        value
      end

      record(7_i32)
      CRYSTAL
    native_generic_free_expect_refusal(
      source,
      "prelude-macro-before-generic",
      AdamasV2::ProjectNativeMacroCallAdmission::REFUSAL_MACRO_SELECTED,
    )

    root_if_source = <<-CRYSTAL
      def record(value : T) : T forall T
        value
      end

      if true
        record(7_i32)
      else
        0_i32
      end
      CRYSTAL
    native_generic_free_expect_refusal(
      root_if_source,
      "prelude-macro-before-generic-root-if",
      AdamasV2::ProjectNativeMacroCallAdmission::REFUSAL_MACRO_SELECTED,
    )
  end

  it "refuses a generic body that violates its declared result type" do
    native_generic_free_expect_refusal(<<-CRYSTAL, "generic-declared-result-mismatch")
      def identity(value : T) : T forall T
        true
      end

      identity(7_i32)
      CRYSTAL
  end

  it "refuses a root primitive contribution before generic compilation" do
    native_generic_free_expect_refusal(<<-CRYSTAL, "source-int32-primitive-contribution")
      struct Int32
      end

      def identity(value : T) : T forall T
        value
      end

      identity(7_i32)
      CRYSTAL
  end
end
