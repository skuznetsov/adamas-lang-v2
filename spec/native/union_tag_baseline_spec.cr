require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private UNION_TAG_BASELINE_FIXTURES = File.join(__DIR__, "fixtures", "union_tag_baseline")

private def check_union_tag_baseline(
  label : String,
  *,
  oracle_driver : String = "puts result",
  expected_stdout : String = "11\n",
  selectors : String? = nil,
  &check : AdamasV2::ProductCompileResult ->
) : Nil
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("union-tag-#{label}") do |project|
    source = File.read(File.join(UNION_TAG_BASELINE_FIXTURES, "#{label}.adm"))
    main = File.join(project, "main.adm")
    File.write(main, source)
    File.write(File.join(project, "selectors.txt"), selectors) if selectors
    File.write(File.join(project, "oracle.cr"), "#{source}\n#{oracle_driver}\n")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project, "oracle.cr")
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq(expected_stdout)

    compiler = AdamasV2::ProductCompiler.new(
      session: AdamasV2::CompileSession.new(
        source_provider: AdamasV2::FileSourceProvider.new(
          project_root: project, workspace_id: "union-tag-baseline", resolution_root_id: "project",
        ),
        unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
        budget: AdamasV2::CompileSessionBudget.new(
          max_units: 2, max_require_edges: 2, max_dependency_depth: 1,
          max_file_bytes: 4_096_i64, max_aggregate_bytes: 8_192_i64,
          parse_budget: AdamasV2::ParseBudget.new,
        ),
        experimental_adamas: true,
      ),
      native_compiler: AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path),
    )

    {"debug", "release"}.each do |mode|
      output = File.join(project, "out-#{mode}")
      result = compiler.compile(
        root_path: main,
        output_directory: output,
        target: AdamasV2::PinnedCrystalProfileLock::TARGET,
        mode: mode,
      )
      sources = result.snapshot.sources
      sources.units[sources.root].language_profile.experimental_adamas?.should be_true
      result.compiled?.should be_false
      File.exists?(output).should be_false
      Dir.glob(File.join(project, ".out-#{mode}.adamas-native-*")).should be_empty
      yield result
    end
  end
end

private def union_tag_baseline_text(result : AdamasV2::ProductCompileResult, span : AdamasV2::SourceSpan) : String
  sources = result.snapshot.sources
  revision = sources.units[sources.root].revision
  span.validate_for!(revision)
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "tagged union test baseline" do
  it "pins exact cast outcomes and the predicate receiver parse boundary" do
    check_union_tag_baseline("exact") do |result|
      result.native_result.should be_nil
      parsed = result.snapshot.parses[result.snapshot.sources.root]
      parsed.status.should eq(AdamasV2::ParseStatus::Unsupported)
      issue = parsed.issue.not_nil!
      issue.message.should eq("IsAPredicate receiver or type is outside the measured syntax shape")
      union_tag_baseline_text(result, issue.range.as(AdamasV2::SourceSpan)).should eq("value.as(Int32 | Bool).is_a?(Int32)")
    end
  end

  it "pins both merged tag outcomes and the native union signature boundary" do
    check_union_tag_baseline("merged") do |result|
      result.snapshot.readiness.ready_for_semantic_phase?.should be_true
      native = result.native_result.not_nil!
      native.executable_path.should be_nil
      issue = native.diagnostic.not_nil!
      issue.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      issue.message.should contain("supported scalar signature")
      union_tag_baseline_text(result, issue.range.as(AdamasV2::SourceSpan)).should start_with(
        "def choose_variant(value : Int32, integer : Bool) : Int32 | Bool\n"
      )
    end
  end

  it "pins outcomes for both runtime-selected variants at a scalar C export" do
    oracle_driver = <<-CRYSTAL
      File.each_line("selectors.txt") do |line|
        puts adamas_union_variant(line.to_i32)
      end
      CRYSTAL
    check_union_tag_baseline(
      "runtime", oracle_driver: oracle_driver, expected_stdout: "1\n10\n", selectors: "42\n-7\n",
    ) do |result|
      result.snapshot.readiness.ready_for_semantic_phase?.should be_true
      issue = result.native_result.not_nil!.diagnostic.not_nil!
      issue.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      issue.message.should eq("if arms must produce the same supported value type")
      union_tag_baseline_text(result, issue.range.as(AdamasV2::SourceSpan)).should eq(
        "if value >= 0\n    value\n  else\n    false\n  end"
      )
    end
  end
end
