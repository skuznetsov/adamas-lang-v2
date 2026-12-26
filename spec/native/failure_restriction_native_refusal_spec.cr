require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private FAILURE_RESTRICTION_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private FAILURE_RESTRICTION_NATIVE_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET

private def failure_restriction_native_session(project_root : String) : AdamasV2::CompileSession
  AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project_root,
      workspace_id: "failure-restriction-native-refusal",
      resolution_root_id: "failure-restriction-native-refusal-root",
    ),
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 4,
      max_require_edges: 4,
      max_dependency_depth: 1,
      max_file_bytes: 16_384_i64,
      max_aggregate_bytes: 32_768_i64,
      parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256),
    ),
    experimental_adamas: true,
  )
end

private def failure_restriction_native_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes).byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def failure_restriction_native_expect_refusal(source : String, label : String, message : String, spelling : String) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("failure-restriction-#{label}") do |project|
    filename = "main.adm"
    root = File.join(project, filename)
    output = File.join(project, "native-output")
    File.write(root, source)

    result = AdamasV2::ProductCompiler.new(
      session: failure_restriction_native_session(project),
      native_compiler: AdamasV2::NativeSliceCompiler.new(FAILURE_RESTRICTION_NATIVE_MANIFEST),
    ).compile(
      root_path: root,
      output_directory: output,
      target: FAILURE_RESTRICTION_NATIVE_TARGET,
      mode: "debug",
    )

    result.compiled?.should be_false
    result.native_result.should_not be_nil
    result.snapshot.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
    revision = result.snapshot.sources.units[result.snapshot.sources.root].revision
    result.snapshot.parses[result.snapshot.sources.root].status.should eq(AdamasV2::ParseStatus::Complete)

    File.exists?(output).should be_false
    Dir.glob(File.join(project, ".native-output.adamas-native-#{Process.pid}-*")).should be_empty
    Dir.children(project).sort.should eq([filename])

    diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq(message)
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    span.validate_for!(revision)
    failure_restriction_native_text(revision, span).should eq(spelling)
  end
end

describe "native typed failure restriction refusal" do
  it "refuses an undeclared error type on an unused standalone function before artifacts" do
    failure_restriction_native_expect_refusal(<<-ADM, "standalone", "expected Int32, Bool, a declared error enum or a union of declared error enums", "FrameError")
      def read(kind : Int32) : Int32 fails FrameError
        case kind
        when 1
          1
        else
          fail => FrameError::Invalid
        end
      end

      1
      ADM
  end

  it "checks the error type of an unused restricted def in a hosted C export before artifacts" do
    failure_restriction_native_expect_refusal(<<-ADM, "hosted", "expected Int32, Bool, a declared error enum or a union of declared error enums", "Missing")
      fun adamas_failure_probe() : Int32
        1
      end

      def read() : Int32 fails Missing
        1
      end
      ADM
  end

  it "reports case lowering separately from the typed failure channel" do
    failure_restriction_native_expect_refusal(<<-ADM, "case", "case expressions are outside the native scalar slice", "case")
      def read(kind : Int32) : Int32 fails Int32
        case kind
        when 1
          1
        else
          fail => 2
        end
      end

      1
      ADM
  end
end
