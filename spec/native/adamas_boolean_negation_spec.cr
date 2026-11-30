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

  {"if", "unless"}.each do |form|
    it "reports an unsupported #{form} modifier at the authored expression" do
      modifier = "value = 1_u64 #{form} left > right"
      source = <<-ADAMAS
        fun conditional_value(left : UInt64, right : UInt64) : UInt64
          value = 0_u64
          #{modifier}
          value
        end
        ADAMAS
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-#{form}-modifier") do |project|
        snapshot = adamas_boolean_negation_snapshot(project, "modifier.adm", source, true)
        output = File.join(project, "native-output")
        result = adamas_boolean_negation_compile(snapshot, output, "debug")
        result.success?.should be_false
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.message.should eq("#{form} modifiers are outside the native scalar slice")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(snapshot.sources.units[snapshot.sources.root].revision)
        span.start_byte.should eq(source.byte_index(modifier).not_nil!.to_i64)
        span.end_byte.should eq(span.start_byte + modifier.bytesize)
        Dir.children(project).should eq(["modifier.adm"])
      end
    end

    {
      "missing-else" => {"  true\n", "an else"},
      "empty-else"   => {"  true\nelse\n", "an else"},
      "empty-then"   => {"else\n  true\n", "a then"},
    }.each do |label, (body, arm)|
      it "reports the #{label} value arm of #{form} at the authored conditional" do
        source = "#{form} true\n#{body}end\n"
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-#{form}-#{label}") do |project|
          snapshot = adamas_boolean_negation_snapshot(project, "prefix.adm", source, true)
          output = File.join(project, "native-output")
          result = adamas_boolean_negation_compile(snapshot, output, "debug")
          result.success?.should be_false
          diagnostic = result.diagnostic.not_nil!
          diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
          diagnostic.message.should eq("#{form} requires #{arm} arm with a value in the native scalar slice")
          span = diagnostic.range.as(AdamasV2::SourceSpan)
          span.validate_for!(snapshot.sources.units[snapshot.sources.root].revision)
          span.start_byte.should eq(0)
          span.end_byte.should eq(source.bytesize - 1)
          Dir.children(project).should eq(["prefix.adm"])
        end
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
