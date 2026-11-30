require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private ADAMAS_BOOLEAN_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private ADAMAS_BOOLEAN_NATIVE_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET

private def adamas_boolean_snapshot(project : String, filename : String, source : String, experimental_adamas : Bool) : AdamasV2::ParsedSourceSnapshot
  root = File.join(project, filename)
  File.write(root, source)
  session = AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project,
      workspace_id: "adamas-boolean-short-circuit",
      resolution_root_id: "adamas-boolean-short-circuit-root",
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

private def adamas_boolean_harness(
  project : String,
  label : String,
  source : String,
  mode : String,
) : String
  snapshot = adamas_boolean_snapshot(project, "main.adm", source, true)
  snapshot.sources.units[snapshot.sources.root].language_profile.experimental_adamas?.should be_true
  output = File.join(project, "native-#{label}-#{mode}")
  result = AdamasV2::NativeSliceCompiler.new(ADAMAS_BOOLEAN_NATIVE_MANIFEST).compile(
    snapshot,
    output,
    ADAMAS_BOOLEAN_NATIVE_TARGET,
    mode,
    harness: true,
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true, stderr.to_s
  stderr.to_s.should eq("")
  stdout.to_s
end

describe "native Adamas Boolean short-circuiting" do
  it "skips overflowing right operands for both spellings in debug and release" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-skip-overflow") do |project|
      source = <<-ADAMAS
        existing = false
        (false && (2147483647 + 1 > 0)) == false &&
        (false and (2147483647 + 1 > 0)) == false &&
        (true || (2147483647 + 1 > 0)) == true &&
        (true or (2147483647 + 1 > 0)) == true &&
        (false && (existing = true)) == false &&
        existing == false
        ADAMAS
      {"debug", "release"}.each do |mode|
        adamas_boolean_harness(project, "skip-overflow", source, mode).should eq("VALUE_BOOL true\n")
      end
    end
  end

  it "propagates right operand overflow only when the Boolean operator takes that edge" do
    cases = {
      {"and-symbol", "true && (2147483647 + 1 > 0)"},
      {"and-word", "true and (2147483647 + 1 > 0)"},
      {"or-symbol", "false || (2147483647 + 1 > 0)"},
      {"or-word", "false or (2147483647 + 1 > 0)"},
    }
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-taken-overflow") do |project|
      {"debug", "release"}.each do |mode|
        cases.each do |label, source|
          output = File.join(project, "native-#{label}-#{mode}")
          snapshot = adamas_boolean_snapshot(project, "main.adm", source, true)
          result = AdamasV2::NativeSliceCompiler.new(ADAMAS_BOOLEAN_NATIVE_MANIFEST).compile(
            snapshot,
            output,
            ADAMAS_BOOLEAN_NATIVE_TARGET,
            mode,
            harness: true,
          )
          result.success?.should be_true, result.diagnostic.try(&.message)
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
          stdout.to_s.should eq("OVERFLOW\n")
          stderr.to_s.should eq("")
        end
      end
    end
  end

  it "evaluates both operands once on taken edges, including called right operands" do
    source = <<-ADAMAS
      def identity(value : Bool) : Bool
        value
      end

      and_left = 0
      and_right = 0
      or_left = 0
      or_right = 0
      and_symbol = ((and_left = and_left + 1) == 1) && identity((and_right = and_right + 1) == 1)
      and_word = ((and_left = and_left + 1) == 2) and identity((and_right = and_right + 1) == 2)
      or_symbol = ((or_left = or_left + 1) == 0) || identity((or_right = or_right + 1) == 1)
      or_word = ((or_left = or_left + 1) == 1) or identity((or_right = or_right + 1) == 2)
      and_symbol && and_word && or_symbol && or_word &&
        and_left == 2 && and_right == 2 && or_left == 2 && or_right == 2
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-once") do |project|
      {"debug", "release"}.each do |mode|
        adamas_boolean_harness(project, "operand-once", source, mode).should eq("VALUE_BOOL true\n")
      end
    end
  end

  it "statically checks a skipped right operand and publishes no native output" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-invalid-rhs") do |project|
      snapshot = adamas_boolean_snapshot(project, "main.adm", "false && 1", true)
      output = File.join(project, "native-output")
      result = AdamasV2::NativeSliceCompiler.new(ADAMAS_BOOLEAN_NATIVE_MANIFEST).compile(
        snapshot,
        output,
        ADAMAS_BOOLEAN_NATIVE_TARGET,
        "debug",
        harness: true,
      )
      result.success?.should be_false
      result.executable_path.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.start_byte.should eq(9)
      span.end_byte.should eq(10)
      File.exists?(output).should be_false
      Dir.glob(File.join(project, ".native-output.adamas-native-*")).should be_empty
    end
  end

  it "refuses a fresh local whose only initialization is in a skipped right operand" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-fresh-rhs") do |project|
      {
        "false and (fresh = true)\nfresh",
        "false and (false && (fresh = true))\nfresh",
      }.each_with_index do |source, index|
        snapshot = adamas_boolean_snapshot(project, "main-#{index}.adm", source, true)
        output = File.join(project, "native-output-#{index}")
        result = AdamasV2::NativeSliceCompiler.new(ADAMAS_BOOLEAN_NATIVE_MANIFEST).compile(
          snapshot,
          output,
          ADAMAS_BOOLEAN_NATIVE_TARGET,
          "debug",
          harness: true,
        )
        result.success?.should be_false
        result.executable_path.should be_nil
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.message.should eq("fresh locals inside a control expression are outside this slice")
        File.exists?(output).should be_false
        Dir.glob(File.join(project, ".native-output-#{index}.adamas-native-*")).should be_empty
      end
    end
  end

  it "keeps syntax accepted in .cr outside this profile's native logical slice" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-bool-cr-refusal") do |project|
      snapshot = adamas_boolean_snapshot(project, "main.cr", "false && true", true)
      snapshot.sources.units[snapshot.sources.root].language_profile.crystal?.should be_true
      output = File.join(project, "native-output")
      result = AdamasV2::NativeSliceCompiler.new(ADAMAS_BOOLEAN_NATIVE_MANIFEST).compile(
        snapshot,
        output,
        ADAMAS_BOOLEAN_NATIVE_TARGET,
        "debug",
        harness: true,
      )
      result.success?.should be_false
      result.executable_path.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("syntax node is outside the scalar slice")
      File.exists?(output).should be_false
      Dir.glob(File.join(project, ".native-output.adamas-native-*")).should be_empty

      source = "false && true"
      revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("adamas-boolean-cr", "mem://adamas-boolean-cr", "root"),
        source.to_slice,
      )
      direct_output = File.join(project, "direct-native-output")
      direct = AdamasV2::NativeSliceCompiler.new(ADAMAS_BOOLEAN_NATIVE_MANIFEST).compile(
        revision,
        direct_output,
        ADAMAS_BOOLEAN_NATIVE_TARGET,
        "debug",
        harness: true,
      )
      direct.success?.should be_false
      direct.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      direct.diagnostic.not_nil!.message.should eq("syntax node is outside the scalar slice")
      File.exists?(direct_output).should be_false
    end
  end

  it "rejects scalar IR whose logical polarity or source profile was forged" do
    source = "true && false"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("adamas-boolean-ir", "mem://adamas-boolean-ir", "root"),
      source.to_slice,
    )
    parse = AdamasV2::Parser.new(
      revision,
      language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
    ).parse
    parse.status.complete?.should be_true, parse.issue.try(&.message)
    lowered = AdamasV2::ScalarLowerer.new(revision).lower(parse.tree.not_nil!)
    lowered.success?.should be_true, lowered.diagnostic.try(&.message)
    tree = lowered.tree.not_nil!
    logical = tree.nodes.find!(&.kind.and?)

    forged_polarity = tree.nodes
    forged_polarity[logical.ref.index.to_i32] = AdamasV2::ScalarNode.new(
      logical.ref,
      AdamasV2::ScalarNodeKind::Or,
      logical.span,
      nil,
      nil,
      nil,
      logical.children,
    )
    expect_raises(ArgumentError, "scalar logical operator does not match its exact source token") do
      AdamasV2::ScalarTree.new(
        tree.revision,
        tree.arena_id,
        tree.root,
        tree.local_count,
        forged_polarity,
        tree.local_types,
        tree.local_names,
        language_profile: tree.language_profile,
      )
    end

    expect_raises(ArgumentError, "scalar logical operators require the ExperimentalAdamas source profile") do
      AdamasV2::ScalarTree.new(
        tree.revision,
        tree.arena_id,
        tree.root,
        tree.local_count,
        tree.nodes,
        tree.local_types,
        tree.local_names,
      )
    end
  end
end
