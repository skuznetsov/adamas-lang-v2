require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private ADAMAS_BOOLEAN_NEGATION_TARGET = AdamasV2::PinnedCrystalProfileLock::TARGET

private def adamas_boolean_negation_snapshot(project : String, filename : String, source : String, experimental_adamas : Bool) : AdamasV2::ParsedSourceSnapshot
  root = File.join(project, filename)
  File.write(root, source)
  session = AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project,
      workspace_id: "adamas-boolean-negation",
      resolution_root_id: "adamas-boolean-negation-root",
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
    experimental_adamas: experimental_adamas,
  )
  snapshot = session.run(root_path: root)
  snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
  snapshot
end

private def adamas_boolean_negation_compile(
  snapshot : AdamasV2::ParsedSourceSnapshot,
  output : String,
  mode : String,
) : AdamasV2::NativeCompileResult
  AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path).compile(
    snapshot,
    output,
    ADAMAS_BOOLEAN_NEGATION_TARGET,
    mode,
    harness: true,
  )
end

private def adamas_boolean_negation_run(result : AdamasV2::NativeCompileResult) : Tuple(String, String, Int32)
  result.success?.should be_true, result.diagnostic.try(&.message)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  {stdout.to_s, stderr.to_s, status.exit_code}
end

describe "native Adamas Boolean negation" do
  it "evaluates Bool ! and prefix unless once with the source if branch order in debug and release" do
    source = <<-ADAMAS
      def flip(value : Bool) : Bool
        !value
      end

      flipped_false = flip(false)
      flipped_true = flip(true)
      negations = 0
      negated = !((negations = negations + 1) == 2)
      visits = 0
      selected = unless ((visits = visits + 1) == 1)
        false
      else
        true
      end
      skipped_overflow = unless true
        (2147483647 + 1) > 0
      else
        false
      end
      flipped_false && !flipped_true && negated && negations == 1 &&
        selected && visits == 1 && !skipped_overflow
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-negation") do |project|
      snapshot = adamas_boolean_negation_snapshot(project, "main.adm", source, true)
      snapshot.sources.units[snapshot.sources.root].language_profile.experimental_adamas?.should be_true
      {"debug", "release"}.each do |mode|
        output = File.join(project, "native-negation-#{mode}")
        stdout, stderr, exit_code = adamas_boolean_negation_run(adamas_boolean_negation_compile(snapshot, output, mode))
        exit_code.should eq(0)
        stdout.should eq("VALUE_BOOL true\n")
        stderr.should eq("")
      end
    end
  end

  it "reports a taken unless overflow through the harness marker and exits normally in debug and release" do
    source = <<-ADAMAS
      unless false
        (2147483647 + 1) > 0
      else
        false
      end
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-negation-overflow") do |project|
      snapshot = adamas_boolean_negation_snapshot(project, "main.adm", source, true)
      {"debug", "release"}.each do |mode|
        output = File.join(project, "native-overflow-#{mode}")
        stdout, stderr, exit_code = adamas_boolean_negation_run(adamas_boolean_negation_compile(snapshot, output, mode))
        exit_code.should eq(0)
        stdout.should eq("OVERFLOW\n")
        stderr.should eq("")
      end
    end
  end

  it "types a non-Bool bang operand at the operand and emits no native artifact" do
    source = "!1\n"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-negation-bad-not") do |project|
      snapshot = adamas_boolean_negation_snapshot(project, "main.adm", source, true)
      output = File.join(project, "native-output")
      result = adamas_boolean_negation_compile(snapshot, output, "debug")
      result.success?.should be_false
      result.executable_path.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.validate_for!(snapshot.sources.units[snapshot.sources.root].revision)
      span.start_byte.should eq(1)
      span.end_byte.should eq(2)
      File.exists?(output).should be_false
      Dir.glob(File.join(project, ".native-output.adamas-native-*")).should be_empty
    end
  end

  it "requires a Bool unless condition and locates the condition before artifact publication" do
    source = "unless 1\n  true\nelse\n  false\nend\n"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-negation-bad-unless") do |project|
      snapshot = adamas_boolean_negation_snapshot(project, "main.adm", source, true)
      output = File.join(project, "native-output")
      result = adamas_boolean_negation_compile(snapshot, output, "debug")
      result.success?.should be_false
      result.executable_path.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.validate_for!(snapshot.sources.units[snapshot.sources.root].revision)
      span.start_byte.should eq(source.index("1").not_nil!.to_i64)
      span.end_byte.should eq(span.start_byte + 1)
      File.exists?(output).should be_false
      Dir.glob(File.join(project, ".native-output.adamas-native-*")).should be_empty
    end
  end

  it "keeps bang negation and unless unavailable to ordinary Crystal native compilation" do
    {
      {"bang", "!true\n"},
      {"unless", "unless true\n  false\nelse\n  true\nend\n"},
    }.each do |label, source|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-negation-cr-#{label}") do |project|
        snapshot = adamas_boolean_negation_snapshot(project, "main.cr", source, true)
        snapshot.sources.units[snapshot.sources.root].language_profile.crystal?.should be_true
        output = File.join(project, "native-output")
        result = adamas_boolean_negation_compile(snapshot, output, "debug")
        result.success?.should be_false
        result.executable_path.should be_nil
        result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        File.exists?(output).should be_false
        Dir.glob(File.join(project, ".native-output.adamas-native-*")).should be_empty
      end
    end
  end

  it "does not admit modifier unless or widen one-armed control results" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-negation-boundary") do |project|
      modifier = adamas_boolean_negation_snapshot(project, "modifier.adm", "true unless false\n", true)
      modifier_output = File.join(project, "native-modifier-output")
      modifier_result = adamas_boolean_negation_compile(modifier, modifier_output, "debug")
      modifier_result.success?.should be_false
      modifier_result.executable_path.should be_nil
      modifier_result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      File.exists?(modifier_output).should be_false

      if_source = "if true\n  true\nend\n"
      unless_source = "unless false\n  true\nend\n"
      if_snapshot = adamas_boolean_negation_snapshot(project, "one-armed-if.adm", if_source, true)
      unless_snapshot = adamas_boolean_negation_snapshot(project, "one-armed-unless.adm", unless_source, true)
      if_result = adamas_boolean_negation_compile(if_snapshot, File.join(project, "one-armed-if-output"), "debug")
      unless_result = adamas_boolean_negation_compile(unless_snapshot, File.join(project, "one-armed-unless-output"), "debug")
      if_result.success?.should be_false
      unless_result.success?.should be_false
      if_diagnostic = if_result.diagnostic.not_nil!
      unless_diagnostic = unless_result.diagnostic.not_nil!
      if_diagnostic.message.should eq("if requires an else arm with a value in the native scalar slice")
      unless_diagnostic.message.should eq("unless requires an else arm with a value in the native scalar slice")
      unless_diagnostic.code.should eq(if_diagnostic.code)
      if_span = if_diagnostic.range.as(AdamasV2::SourceSpan)
      unless_span = unless_diagnostic.range.as(AdamasV2::SourceSpan)
      if_span.validate_for!(if_snapshot.sources.units[if_snapshot.sources.root].revision)
      unless_span.validate_for!(unless_snapshot.sources.units[unless_snapshot.sources.root].revision)
      if_span.start_byte.should eq(if_source.index("if true").not_nil!.to_i64)
      unless_span.start_byte.should eq(unless_source.index("unless false").not_nil!.to_i64)
      if_span.end_byte.should eq(if_source.index("end").not_nil!.to_i64 + "end".bytesize)
      unless_span.end_byte.should eq(unless_source.index("end").not_nil!.to_i64 + "end".bytesize)
      File.exists?(File.join(project, "one-armed-if-output")).should be_false
      File.exists?(File.join(project, "one-armed-unless-output")).should be_false

      {
        {"if", "if true\n  true\nelse\nend\n"},
        {"unless", "unless false\n  true\nelse\nend\n"},
      }.each do |form, source|
        snapshot = adamas_boolean_negation_snapshot(project, "empty-else-#{form}.adm", source, true)
        result = adamas_boolean_negation_compile(snapshot, File.join(project, "empty-else-#{form}-output"), "debug")
        diagnostic = result.diagnostic.not_nil!
        diagnostic.message.should eq("#{form} requires an else arm with a value in the native scalar slice")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(snapshot.sources.units[snapshot.sources.root].revision)
        span.start_byte.should eq(0)
        span.end_byte.should eq(source.index("end").not_nil!.to_i64 + "end".bytesize)
        File.exists?(File.join(project, "empty-else-#{form}-output")).should be_false
      end
    end
  end

  it "rejects a syntax tree from another source revision before using its bang token" do
    source = "!true\n"
    original = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("adamas-bool-negation-foreign", "mem://adamas-bool-negation/foreign", "root"),
      source.to_slice,
    )
    foreign = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("adamas-bool-negation-foreign", "mem://adamas-bool-negation/other", "root"),
      source.to_slice,
    )
    parsed = AdamasV2::Parser.new(original).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    not_node = tree.nodes.find(&.kind.not?).not_nil!
    result = AdamasV2::ScalarLowerer.new(foreign).lower_roots(tree, [not_node.ref], not_node.span)
    result.success?.should be_false
    result.tree.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidScalarTree)
    result.diagnostic.not_nil!.range.should be_nil
  end
end
