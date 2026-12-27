require "spec"
require "digest/sha256"
require "file_utils"
require "json"
require "../../src/adamas_v2"
require "../support/native_crash_report"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def native_temp_root : String
  ENV.fetch("TMPDIR", "/private/tmp")
end

private def native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("native-spec", "mem://native-slice/#{label}", "root"),
    source.to_slice
  )
end

private def native_scalar_tree_for_span(
  source : String,
  label : String,
  start_byte : Int64,
  end_byte : Int64,
  value : Int32,
) : AdamasV2::ScalarTree
  revision = native_revision(source, label)
  arena = AdamasV2::ArenaId.create(revision, label)
  span = AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
  literal_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  literal = AdamasV2::ScalarNode.new(
    literal_ref,
    AdamasV2::ScalarNodeKind::Int32Literal,
    span,
    value,
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  root = AdamasV2::ScalarNode.new(
    root_ref,
    AdamasV2::ScalarNodeKind::Sequence,
    span,
    nil,
    nil,
    nil,
    [literal_ref]
  )
  AdamasV2::ScalarTree.new(revision, arena, root_ref, 0_i32, [literal, root])
end

private def native_output(label : String) : String
  File.join(native_temp_root, "adamas-native-#{Process.pid}-#{label}")
end

private def assert_harness_outcome(source : String, label : String, mode : String, expected : String) : Nil
  output = native_output(label)
  FileUtils.rm_rf(output)
  revision = native_revision(source, label)
  result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(revision, output, NATIVE_TARGET, mode, true)
  unless result.success?
    raise "native compile failed for #{label}: #{result.diagnostic.try(&.message)}"
  end
  result.diagnostic.should be_nil
  File.basename(result.executable_path.not_nil!).should eq("program")
  {"module.ll", "module.bc", "module.opt.bc", "module.o", "program"}.each do |name|
    File.file?(File.join(output, name)).should be_true
  end
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq(expected)
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(output) if output
end

private def assert_product_outcome(source : String, label : String, mode : String = "debug") : Nil
  output = native_output(label)
  FileUtils.rm_rf(output)
  revision = native_revision(source, label)
  result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(revision, output, NATIVE_TARGET, mode, false)
  unless result.success?
    raise "native product compile failed for #{label}: #{result.diagnostic.try(&.message)}"
  end
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq("")
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(output) if output
end

private def assert_native_diagnostic(
  source : String,
  label : String,
  expected_code : AdamasV2::NativeDiagnosticCode,
) : Nil
  output = native_output(label)
  FileUtils.rm_rf(output)
  revision = native_revision(source, label)
  AdamasV2::Parser.new(revision).parse.status.complete?.should be_true
  result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(revision, output, NATIVE_TARGET, "debug", true)
  result.success?.should be_false
  diagnostic = result.diagnostic.not_nil!
  diagnostic.code.should eq(expected_code)
  File.exists?(output).should be_false
  Dir.glob(File.join(native_temp_root, ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
ensure
  FileUtils.rm_rf(output) if output
end

private def assert_receiver_generic_native_refusal(
  source : String,
  label : String,
  expected_code : AdamasV2::NativeDiagnosticCode,
  method_span : Bool,
) : Nil
  output = native_output(label)
  FileUtils.rm_rf(output)
  revision = native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  method = tree.nodes.find! { |node| node.kind.method_def? && node.name == "answer" }
  signature = tree.resolve(method.children[1])
  expected_range = if method_span
                     method.span
                   else
                     tree.resolve(signature.children.last).span
                   end

  result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(revision, output, NATIVE_TARGET, "debug", true)
  result.success?.should be_false
  result.executable_path.should be_nil
  diagnostic = result.diagnostic.not_nil!
  diagnostic.code.should eq(expected_code)
  diagnostic.range.should be_a(AdamasV2::SourceSpan)
  diagnostic_span = diagnostic.range.as(AdamasV2::SourceSpan)
  diagnostic_span.validate_for!(revision)
  diagnostic_span.start_byte.should eq(expected_range.start_byte)
  diagnostic_span.end_byte.should eq(expected_range.end_byte)
  File.exists?(output).should be_false
  Dir.glob(File.join(native_temp_root, ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
ensure
  FileUtils.rm_rf(output) if output
end

private def scalar_chain_components(
  revision : AdamasV2::SourceRevision,
  operators : Array(String),
  policies : Array(AdamasV2::CompareMiddlePolicy),
)
  arena = AdamasV2::ArenaId.create(revision, "compare-chain-validation")
  operand_spans = [
    AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
    AdamasV2::SourceSpan.new(revision, 4_i64, 5_i64),
    AdamasV2::SourceSpan.new(revision, 8_i64, 9_i64),
  ]
  operand_values = [1_i32, 2_i32, 3_i32]
  operands = [] of AdamasV2::ScalarNode
  operand_refs = [] of AdamasV2::NodeRef
  3.times do |index|
    ref = AdamasV2::NodeRef.new(arena, index.to_i64)
    operand_refs << ref
    operands << AdamasV2::ScalarNode.new(
      ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      operand_spans[index],
      operand_values[index],
      nil,
      nil,
      [] of AdamasV2::NodeRef
    )
  end
  chain_ref = AdamasV2::NodeRef.new(arena, 3_i64)
  chain = AdamasV2::ScalarNode.new(
    chain_ref,
    AdamasV2::ScalarNodeKind::CompareChain,
    AdamasV2::SourceSpan.new(revision, 0_i64, 9_i64),
    nil,
    nil,
    nil,
    operand_refs,
    nil,
    operators,
    policies
  )
  root_ref = AdamasV2::NodeRef.new(arena, 4_i64)
  root = AdamasV2::ScalarNode.new(
    root_ref,
    AdamasV2::ScalarNodeKind::Sequence,
    AdamasV2::SourceSpan.new(revision, 0_i64, 9_i64),
    nil,
    nil,
    nil,
    [chain_ref]
  )
  {arena, root_ref, operands + [chain, root], chain_ref}
end

describe AdamasV2::NativeSliceCompiler do
  it "keeps parsed receiver property writes outside native lowering" do
    assert_native_diagnostic(
      "x = 1_i32\nx.value = 2_i32",
      "receiver-property-write-native-refusal",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
  end

  it "keeps direct-self Generic parameter methods outside native lowering after a complete syntax parse" do
    source = "class GenericParameterNativeGuard\n  def self.answer(value : Array(Int32)) : Int32\n    42\n  end\nend\nGenericParameterNativeGuard.answer(1)\n"
    assert_receiver_generic_native_refusal(
      source,
      "receiver-generic-parameter",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      true
    )
  end

  it "keeps direct-self Generic result methods outside native lowering after a complete syntax parse" do
    source = "class GenericResultNativeGuard\n  def self.answer : Array(Int32)\n    42\n  end\nend\nGenericResultNativeGuard.answer()\n"
    assert_receiver_generic_native_refusal(
      source,
      "receiver-generic-result",
      AdamasV2::NativeDiagnosticCode::InvalidType,
      false
    )
  end

  it "keeps direct-self Nilable Generic results outside native lowering after a complete syntax parse" do
    source = "class NilableGenericResultNativeGuard\n  def self.answer : Array(Int32)?\n    42\n  end\nend\nNilableGenericResultNativeGuard.answer()\n"
    assert_receiver_generic_native_refusal(
      source,
      "receiver-nilable-generic-result",
      AdamasV2::NativeDiagnosticCode::InvalidType,
      false
    )
  end

  it "compiles a count-up factorial with a loop and returns 120" do
    source = "n = 5; acc = 1; i = 1\nwhile i <= n\n  acc = acc * i\n  i = i + 1\nend\nacc"
    {"debug", "release"}.each do |mode|
      assert_harness_outcome(source, "factorial-control-#{mode}", mode, "VALUE 120\n")
    end
  end

  it "executes typed branches, comparisons, and Bool results" do
    cases = {
      {"int-zero-is-truthy", "if 0\n  11\nelse\n  22\nend", "VALUE 11\n"},
      {"false-branch", "if false\n  11\nelse\n  22\nend", "VALUE 22\n"},
      {"integer-comparison", "if 2 < 1\n  true\nelse\n  false\nend", "VALUE_BOOL false\n"},
      {"full-range-comparison", "-2147483648 < 2147483647", "VALUE_BOOL true\n"},
      {"bool-equality", "true == false", "VALUE_BOOL false\n"},
      {"bool-inequality", "true != false", "VALUE_BOOL true\n"},
      {"integer-equality", "2 == 2", "VALUE_BOOL true\n"},
      {"nested-if-in-arithmetic", "if true\n  (if false\n    4\n  else\n    5\n  end) + 1\nelse\n  9\nend", "VALUE 6\n"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source, expected|
        assert_harness_outcome(source, "#{label}-#{mode}", mode, expected)
      end
    end
  end

  it "preserves predeclared local types and loop effects across control flow" do
    cases = {
      {"branch-write", "n = 0\nif true\n  n = 5\nelse\n  n = 8\nend\nn", "VALUE 5\n"},
      {"bool-loop-condition", "running = true\nwhile running\n  running = false\nend\nrunning", "VALUE_BOOL false\n"},
      {"mixed-bool-int-locals", "flag = true\ncount = 0\nwhile flag\n  flag = false\n  count = count + 1\nend\nif flag\n  count\nelse\n  count + 4\nend", "VALUE 5\n"},
      {"nested-loops", "i = 0\nj = 0\ntotal = 0\nwhile i < 2\n  j = 0\n  while j < 3\n    total = total + 1\n    j = j + 1\n  end\n  i = i + 1\nend\ntotal", "VALUE 6\n"},
      {"false-loop-no-value", "i = 0\nwhile i < 0\n  i = i + 1\nend", "NO_VALUE\n"},
      {"while-no-value-in-sequence", "i = 0\nwhile i < 0\n  i = i + 1\nend\ni = i + 1\nwhile i < 0\n  i = i + 1\nend", "NO_VALUE\n"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source, expected|
        assert_harness_outcome(source, "#{label}-#{mode}", mode, expected)
      end
    end
  end

  it "evaluates only the selected branch and preserves checked overflow" do
    cases = {
      {"untaken-overflow-arm", "if false\n  2147483647 + 1\nelse\n  7\nend", "VALUE 7\n"},
      {"selected-overflow-arm", "if true\n  2147483647 + 1\nelse\n  7\nend", "OVERFLOW\n"},
      {"condition-overflow", "if (2147483647 + 1) > 0\n  7\nelse\n  9\nend", "OVERFLOW\n"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source, expected|
        assert_harness_outcome(source, "#{label}-#{mode}", mode, expected)
      end
    end
  end

  it "refuses an untyped root MethodDef without dropping it beside a typed FunctionDef" do
    cases = {
      {"alone", "def plain_add(value)\n  value + 1\nend\n\nplain_add(1)\n"},
      {"mixed", "def typed_add(value : Int32) : Int32\n  value + 1\nend\n\ndef plain_add(value)\n  value + 1\nend\n\nplain_add(1)\n"},
    }
    cases.each do |label, source|
      output = native_output("root-method-def-#{label}")
      begin
        FileUtils.rm_rf(output)
        revision = native_revision(source, "root-method-def-#{label}")
        parsed = AdamasV2::Parser.new(revision).parse
        parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
        method = parsed.tree.not_nil!.nodes.find do |node|
          node.kind.method_def? && node.name == "plain_add"
        end.not_nil!
        result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(
          revision,
          output,
          NATIVE_TARGET,
          "debug",
          true
        )
        result.success?.should be_false
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic_span = diagnostic.range.as(AdamasV2::SourceSpan)
        diagnostic_span.validate_for!(revision)
        diagnostic_span.start_byte.should eq(method.span.start_byte)
        diagnostic_span.end_byte.should eq(method.span.end_byte)
        refused_source = String.new(
          revision.bytes[diagnostic_span.start_byte.to_i...diagnostic_span.end_byte.to_i]
        )
        refused_source.should contain("def plain_add")
        File.exists?(output).should be_false
      ensure
        FileUtils.rm_rf(output)
      end
    end
  end

  it "distinguishes pin-invalid types from valid unsupported type flow" do
    assert_native_diagnostic("true < false", "bool-ordering", AdamasV2::NativeDiagnosticCode::InvalidType)
    assert_native_diagnostic("x = true\nx + 1", "bool-arithmetic", AdamasV2::NativeDiagnosticCode::InvalidType)
    assert_native_diagnostic(
      "if true\n  fresh = 1\nelse\n  2\nend",
      "fresh-control-local",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
    assert_native_diagnostic(
      "x = 1\nif true\n  x = true\nelse\n  x = 2\nend",
      "control-local-widening",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
    assert_native_diagnostic(
      "if true\n  1\nelse\n  false\nend",
      "mixed-if-arms",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
    assert_native_diagnostic(
      "x = while false\n  1\nend",
      "no-value-assignment",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
    assert_native_diagnostic(
      "if while false\n  1\nend\n  11\nelse\n  22\nend",
      "no-value-condition",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
  end

  it "preserves no-value and full-width Int32 outcomes in debug and optimized release" do
    cases = {
      {"empty", "", "NO_VALUE\n"},
      {"trivia", "# only trivia\n;", "NO_VALUE\n"},
      {"zero", "0", "VALUE 0\n"},
      {"precedence", "1 + 2 * 3", "VALUE 7\n"},
      {"reassign", "a = 40; a = a + 2; a * 1", "VALUE 42\n"},
      {"maximum", "2147483647", "VALUE 2147483647\n"},
      {"square", "46340 * 46340", "VALUE 2147395600\n"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source, expected|
        assert_harness_outcome(source, "#{label}-#{mode}", mode, expected)
      end
    end
  end

  it "lowers signed Int32 literals, unary operators, and binary subtraction" do
    cases = {
      {"binary-subtraction", "x = 5; x = x - 2; x", "VALUE 3\n"},
      {"bound-local-signed-subtraction", "x = 5; x = x -2; x", "VALUE 3\n"},
      {"subtraction", "1 - 2", "VALUE -1\n"},
      {"negative-one-literal", "-1", "VALUE -1\n"},
      {"positive-one-literal", "+1", "VALUE 1\n"},
      {"negative-zero-literal", "-0", "VALUE 0\n"},
      {"positive-zero-literal", "+0", "VALUE 0\n"},
      {"signed-minimum", "-2147483648", "VALUE -2147483648\n"},
      {"unary-positive", "x = 41; +(x)", "VALUE 41\n"},
      {"runtime-negation", "x = 1; -x", "VALUE -1\n"},
      {"nested-unary", "- -2", "VALUE 2\n"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source, expected|
        assert_harness_outcome(source, "signed-#{label}-#{mode}", mode, expected)
      end
    end
  end

  it "wraps binary Int32 subtraction with left-to-right single evaluation" do
    cases = {
      {"minimum-minus-one", "(-2147483648_i32) &- 1_i32", "VALUE 2147483647\n"},
      {"maximum-minus-negative-one", "2147483647_i32 &- (-1_i32)", "VALUE -2147483648\n"},
      {"left-to-right-single-evaluation", "counter = 0\nresult = (counter = counter + 1) &- (counter = counter + 1)\nresult + counter", "VALUE 1\n"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source, expected|
        assert_harness_outcome(source, "wrapping-subtraction-#{label}-#{mode}", mode, expected)
      end
    end
  end

  it "authenticates wrapping subtraction from one exact code token" do
    revision = native_revision("1 &- 2", "wrapping-subtraction-source-token")
    owner = AdamasV2::ArenaId.create(revision, "wrapping-subtraction")
    left_ref = AdamasV2::NodeRef.new(owner, 0_i64)
    right_ref = AdamasV2::NodeRef.new(owner, 1_i64)
    subtract_ref = AdamasV2::NodeRef.new(owner, 2_i64)
    root_ref = AdamasV2::NodeRef.new(owner, 3_i64)
    left = AdamasV2::ScalarNode.new(
      left_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      1_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef,
    )
    right = AdamasV2::ScalarNode.new(
      right_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(revision, 5_i64, 6_i64),
      2_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef,
    )
    subtract = AdamasV2::ScalarNode.new(
      subtract_ref,
      AdamasV2::ScalarNodeKind::SubtractWrapping,
      AdamasV2::SourceSpan.new(revision, 0_i64, 6_i64),
      nil,
      nil,
      nil,
      [left_ref, right_ref],
      operator_span: AdamasV2::SourceSpan.new(revision, 2_i64, 4_i64),
    )
    root = AdamasV2::ScalarNode.new(
      root_ref,
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(revision, 0_i64, 6_i64),
      nil,
      nil,
      nil,
      [subtract_ref],
    )
    AdamasV2::ScalarTree.new(revision, owner, root_ref, 0_i32, [left, right, subtract, root])

    forged_revision = native_revision("1 # &-\n2", "wrapping-subtraction-comment-forgery")
    forged_owner = AdamasV2::ArenaId.create(forged_revision, "wrapping-subtraction-forgery")
    forged_left_ref = AdamasV2::NodeRef.new(forged_owner, 0_i64)
    forged_right_ref = AdamasV2::NodeRef.new(forged_owner, 1_i64)
    forged_subtract_ref = AdamasV2::NodeRef.new(forged_owner, 2_i64)
    forged_root_ref = AdamasV2::NodeRef.new(forged_owner, 3_i64)
    forged_left = AdamasV2::ScalarNode.new(
      forged_left_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(forged_revision, 0_i64, 1_i64),
      1_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef,
    )
    forged_right = AdamasV2::ScalarNode.new(
      forged_right_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(forged_revision, 7_i64, 8_i64),
      2_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef,
    )
    forged_subtract = AdamasV2::ScalarNode.new(
      forged_subtract_ref,
      AdamasV2::ScalarNodeKind::SubtractWrapping,
      AdamasV2::SourceSpan.new(forged_revision, 0_i64, 8_i64),
      nil,
      nil,
      nil,
      [forged_left_ref, forged_right_ref],
      operator_span: AdamasV2::SourceSpan.new(forged_revision, 4_i64, 6_i64),
    )
    forged_root = AdamasV2::ScalarNode.new(
      forged_root_ref,
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(forged_revision, 0_i64, 8_i64),
      nil,
      nil,
      nil,
      [forged_subtract_ref],
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(
        forged_revision,
        forged_owner,
        forged_root_ref,
        0_i32,
        [forged_left, forged_right, forged_subtract, forged_root],
      )
    end

    dropped_token_revision = native_revision("1 +2 &- 3", "wrapping-subtraction-dropped-token-forgery")
    dropped_token_owner = AdamasV2::ArenaId.create(dropped_token_revision, "wrapping-subtraction-dropped-token")
    dropped_token_left_ref = AdamasV2::NodeRef.new(dropped_token_owner, 0_i64)
    dropped_token_right_ref = AdamasV2::NodeRef.new(dropped_token_owner, 1_i64)
    dropped_token_subtract_ref = AdamasV2::NodeRef.new(dropped_token_owner, 2_i64)
    dropped_token_root_ref = AdamasV2::NodeRef.new(dropped_token_owner, 3_i64)
    dropped_token_left = AdamasV2::ScalarNode.new(
      dropped_token_left_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(dropped_token_revision, 0_i64, 1_i64),
      1_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef,
    )
    dropped_token_right = AdamasV2::ScalarNode.new(
      dropped_token_right_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(dropped_token_revision, 8_i64, 9_i64),
      3_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef,
    )
    dropped_token_subtract = AdamasV2::ScalarNode.new(
      dropped_token_subtract_ref,
      AdamasV2::ScalarNodeKind::SubtractWrapping,
      AdamasV2::SourceSpan.new(dropped_token_revision, 0_i64, 9_i64),
      nil,
      nil,
      nil,
      [dropped_token_left_ref, dropped_token_right_ref],
      operator_span: AdamasV2::SourceSpan.new(dropped_token_revision, 5_i64, 7_i64),
    )
    dropped_token_root = AdamasV2::ScalarNode.new(
      dropped_token_root_ref,
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(dropped_token_revision, 0_i64, 9_i64),
      nil,
      nil,
      nil,
      [dropped_token_subtract_ref],
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(
        dropped_token_revision,
        dropped_token_owner,
        dropped_token_root_ref,
        0_i32,
        [dropped_token_left, dropped_token_right, dropped_token_subtract, dropped_token_root],
      )
    end

    newline_operator_revision = native_revision("1\n&-2", "wrapping-subtraction-newline-before-operator-forgery")
    newline_operator_owner = AdamasV2::ArenaId.create(newline_operator_revision, "wrapping-subtraction-newline-operator")
    newline_left_ref = AdamasV2::NodeRef.new(newline_operator_owner, 0_i64)
    newline_right_ref = AdamasV2::NodeRef.new(newline_operator_owner, 1_i64)
    newline_subtract_ref = AdamasV2::NodeRef.new(newline_operator_owner, 2_i64)
    newline_root_ref = AdamasV2::NodeRef.new(newline_operator_owner, 3_i64)
    newline_left = AdamasV2::ScalarNode.new(
      newline_left_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(newline_operator_revision, 0_i64, 1_i64),
      1_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef,
    )
    newline_right = AdamasV2::ScalarNode.new(
      newline_right_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(newline_operator_revision, 4_i64, 5_i64),
      2_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef,
    )
    newline_subtract = AdamasV2::ScalarNode.new(
      newline_subtract_ref,
      AdamasV2::ScalarNodeKind::SubtractWrapping,
      AdamasV2::SourceSpan.new(newline_operator_revision, 0_i64, 5_i64),
      nil,
      nil,
      nil,
      [newline_left_ref, newline_right_ref],
      operator_span: AdamasV2::SourceSpan.new(newline_operator_revision, 2_i64, 4_i64),
    )
    newline_root = AdamasV2::ScalarNode.new(
      newline_root_ref,
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(newline_operator_revision, 0_i64, 5_i64),
      nil,
      nil,
      nil,
      [newline_subtract_ref],
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(
        newline_operator_revision,
        newline_operator_owner,
        newline_root_ref,
        0_i32,
        [newline_left, newline_right, newline_subtract, newline_root],
      )
    end
  end

  it "lowers source-validated signed Int32 suffix and hexadecimal literals" do
    cases = {
      {"typed-positive", "7_i32", "VALUE 7\n"},
      {"typed-separated-maximum", "2_147_483_647_i32", "VALUE 2147483647\n"},
      {"typed-separated-minimum", "-2_147_483_648_i32", "VALUE -2147483648\n"},
      {"hexadecimal-maximum", "0x7fff_ffff", "VALUE 2147483647\n"},
      {"hexadecimal-minimum", "-0x8000_0000", "VALUE -2147483648\n"},
      {"typed-hexadecimal-maximum", "0x7fff_ffff_i32", "VALUE 2147483647\n"},
      {"typed-hexadecimal-minimum", "-0x8000_0000_i32", "VALUE -2147483648\n"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source, expected|
        assert_harness_outcome(source, "int32-form-#{label}-#{mode}", mode, expected)
      end
    end
  end

  it "passes a typed Int32 literal through an ordinary scalar function call" do
    source = "def identity(value : Int32) : Int32\n  value\nend\nidentity(7_i32)\n"
    {"debug", "release"}.each do |mode|
      assert_harness_outcome(source, "typed-int32-identity-#{mode}", mode, "VALUE 7\n")
    end
  end

  it "keeps other integer widths and values outside Int32 fail-closed" do
    {
      {"explicit-int64", "7_i64"},
      {"explicit-uint32", "7_u32"},
      {"explicit-uint8", "7_u8"},
      {"unsigned-hex", "0x7fff_ffff_u32"},
      {"positive-int32-overflow", "2147483648"},
      {"positive-hex-int32-overflow", "0x8000_0000"},
    }.each do |label, source|
      assert_native_diagnostic(source, "int32-refusal-#{label}", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    end
  end

  it "checks subtraction and runtime negation overflow before later or enclosing work" do
    cases = {
      {"sub-minimum-overflow", "x = -2147483648; x - 1"},
      {"negate-minimum-overflow", "x = -2147483648; -x"},
      {"nested-negate-overflow", "-(-2147483648)"},
      {"negate-overflow-then-zero", "-(-2147483648); 0"},
      {"negate-overflow-in-multiply", "0 * (-(-2147483648))"},
      {"untaken-negate-overflow", "if false\n  -(-2147483648)\nelse\n  7\nend"},
      {"selected-negate-overflow", "if true\n  -(-2147483648)\nelse\n  7\nend"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source|
        expected = label == "untaken-negate-overflow" ? "VALUE 7\n" : "OVERFLOW\n"
        assert_harness_outcome(source, "signed-#{label}-#{mode}", mode, expected)
      end
    end
  end

  it "keeps signed arithmetic type failures and out-of-range literals fail-closed" do
    assert_native_diagnostic("+true", "unary-positive-bool", AdamasV2::NativeDiagnosticCode::InvalidType)
    assert_native_diagnostic("-false", "unary-negative-bool", AdamasV2::NativeDiagnosticCode::InvalidType)
    assert_native_diagnostic("&-1", "unary-wrapping-negative-int32", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    assert_native_diagnostic("2 &* 3", "wrapping-multiplication-int32", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    assert_native_diagnostic("true - false", "bool-subtraction", AdamasV2::NativeDiagnosticCode::InvalidType)
    assert_native_diagnostic(
      "1 < 2 == true",
      "relational-right-mixed-equality-unsupported",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
    assert_native_diagnostic("2147483648", "positive-int32-overflow-literal", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    assert_native_diagnostic("-2147483649", "negative-int32-overflow-literal", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "keeps mixed-type comparison chains fail-closed while preserving grouping" do
    assert_native_diagnostic("true == 1 < 2", "mixed-type-comparison-chain", AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    {"debug", "release"}.each do |mode|
      assert_harness_outcome("(true == false) == false", "grouped-comparison-#{mode}", mode, "VALUE_BOOL true\n")
    end
  end

  it "evaluates a repeated equality chain left to right" do
    assert_harness_outcome("true == false == false", "chain-bool-associativity", "debug", "VALUE_BOOL false\n")
  end

  it "evaluates mixed equality and relational operators as one chain" do
    assert_harness_outcome("1 == 2 < 3", "chain-mixed-operators", "debug", "VALUE_BOOL false\n")
  end

  it "keeps a right-side comparison out of the receiver-spine chain" do
    assert_native_diagnostic(
      "1 == 2 < 3 == 4",
      "chain-rhs-comparison-is-invalid-tail",
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
  end

  it "evaluates a multi-edge relational chain" do
    assert_harness_outcome("1 < 2 < 3 < 4", "chain-three-edges", "debug", "VALUE_BOOL true\n")
  end

  it "executes an Adamas comparison chain with one middle call and a conditional tail" do
    source = <<-ADAMAS
      def answer() : Int32
        10
      end

      inside = if 1 < answer() <= 10
        1
      else
        0
      end

      low = 1
      at_lower = if 1 < low <= (2147483647 + 1)
        10
      else
        0
      end

      high = 11
      above = if 1 < high <= 10
        100
      else
        0
      end

      inside + at_lower + above
      ADAMAS

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-comparison-chain") do |project|
      entrypoint = File.join(project, "main.adm")
      File.write(entrypoint, source)
      session = AdamasV2::CompileSession.new(
        source_provider: AdamasV2::FileSourceProvider.new(
          project_root: project, workspace_id: "adamas-comparison-chain", resolution_root_id: "project",
        ),
        unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
        budget: AdamasV2::CompileSessionBudget.new(
          max_units: 8, max_require_edges: 16, max_dependency_depth: 4,
          max_file_bytes: 65_536_i64, max_aggregate_bytes: 65_536_i64,
          parse_budget: AdamasV2::ParseBudget.new,
        ),
        experimental_adamas: true,
      )
      snapshot = session.run(root_path: entrypoint)
      snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
      snapshot.sources.units[snapshot.sources.root].language_profile.experimental_adamas?.should be_true

      compiler = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST)
      {"debug", "release"}.each do |mode|
        output = File.join(project, mode)
        result = compiler.compile(snapshot, output, NATIVE_TARGET, mode, harness: true)
        result.success?.should be_true, result.diagnostic.try(&.message)
        ir = File.read(File.join(output, "module.ll"))
        ir.lines.count(&.includes?(" = call i1 @adamas_project_fn")).should eq(1)

        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
        status.success?.should be_true, stderr.to_s
        stdout.to_s.should eq("VALUE 1\n")
        stderr.to_s.should eq("")
      end
    end
  end

  it "checks the receiver-spine right edge even after a selected comparison" do
    assert_native_diagnostic(
      "1 < 2 < true",
      "chain-selected-invalid-edge",
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
  end

  it "statically checks an invalid edge hidden behind a false comparison" do
    assert_native_diagnostic(
      "3 < 2 < true",
      "chain-unreachable-invalid-edge",
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
  end

  it "keeps a grouped comparison as one middle operand in an outer chain" do
    assert_harness_outcome("false == (1 < 2) == false", "chain-grouped-middle", "debug", "VALUE_BOOL false\n")
  end

  it "materializes a complex middle operand once in debug mode" do
    source = "x = 2\n1 < (if true\n  x = x + 1\n  x\nelse\n  x\nend) < 5\nx"
    assert_harness_outcome(source, "chain-middle-assignment-once-debug", "debug", "VALUE 3\n")
  end

  it "skips a later overflowing operand after a false edge" do
    assert_harness_outcome("3 < 2 < (2147483647 + 1)", "chain-skips-overflow-debug", "debug", "VALUE_BOOL false\n")
  end

  it "propagates overflow from a later operand after a true edge" do
    assert_harness_outcome("1 < 2 < (2147483647 + 1)", "chain-reaches-overflow-debug", "debug", "OVERFLOW\n")
  end

  it "evaluates comparison chains inside loop conditions" do
    source = "i = 0\nwhile i < 3 < 4\n  i = i + 1\nend\ni"
    assert_harness_outcome(source, "chain-in-while-condition", "debug", "VALUE 3\n")
  end

  it "rejects a fresh local introduced only in a conditional chain tail" do
    assert_native_diagnostic(
      "true == false == if true\n  fresh = true\n  true\nelse\n  false\nend",
      "chain-conditional-fresh-local",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
  end

  it "reports checked overflow before later or enclosing computations in both modes" do
    cases = {
      {"add-overflow", "2147483647 + 1"},
      {"multiply-overflow", "50000 * 50000"},
      {"add-overflow-then-zero", "2147483647 + 1; 0"},
      {"multiply-overflow-then-zero", "50000 * 50000; 0"},
      {"nested-overflow", "0 * (2147483647 + 1)"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source|
        assert_harness_outcome(source, "#{label}-#{mode}", mode, "OVERFLOW\n")
      end
    end
  end

  it "keeps successful product programs silent and makes product overflow fail nonzero" do
    assert_product_outcome("", "product-empty")
    assert_product_outcome("# only trivia\n;", "product-trivia")
    assert_product_outcome("1 + 2 * 3", "product-value")

    output = native_output("product-overflow")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(
      native_revision("2147483647 + 1; 0", "product-overflow"),
      output,
      NATIVE_TARGET,
      "debug",
      false
    )
    result.success?.should be_true
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = AdamasV2::SpecSupport::NativeCrashReport.run(result.executable_path.not_nil!, output: stdout, error: stderr)
    status.success?.should be_false
    stdout.to_s.should eq("")
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "rejects unresolved names without publishing any output" do
    output = native_output("unresolved")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(
      native_revision("missing", "unresolved"), output, NATIVE_TARGET, "debug", true
    )
    result.success?.should be_false
    result.diagnostic.not_nil!.code.unresolved_implicit_call?.should be_true
    File.exists?(output).should be_false
    Dir.glob(File.join(native_temp_root, ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "preserves every pre-existing output entry, including a dangling symlink" do
    compiler = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST)
    source = native_revision("1", "existing-output")

    directory = native_output("existing-directory")
    FileUtils.rm_rf(directory)
    Dir.mkdir(directory)
    sentinel = File.join(directory, "sentinel")
    File.write(sentinel, "preserve me")
    result = compiler.compile(source, directory, NATIVE_TARGET, "debug", true)
    result.success?.should be_false
    result.diagnostic.not_nil!.code.output_exists?.should be_true
    File.read(sentinel).should eq("preserve me")

    file = native_output("existing-file")
    FileUtils.rm_rf(file)
    File.write(file, "keep file")
    file_result = compiler.compile(source, file, NATIVE_TARGET, "debug", true)
    file_result.success?.should be_false
    file_result.diagnostic.not_nil!.code.output_exists?.should be_true
    File.read(file).should eq("keep file")

    symlink = native_output("dangling-symlink")
    FileUtils.rm_rf(symlink)
    File.symlink("missing-target", symlink)
    link_result = compiler.compile(source, symlink, NATIVE_TARGET, "debug", true)
    link_result.success?.should be_false
    link_result.diagnostic.not_nil!.code.output_exists?.should be_true
    File.symlink?(symlink).should be_true
  ensure
    FileUtils.rm_rf(directory) if directory
    FileUtils.rm_rf(file) if file
    FileUtils.rm_rf(symlink) if symlink
  end

  it "rejects target and manifest drift before creating output" do
    compiler = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST)
    source = native_revision("1", "target-and-manifest-drift")
    wrong_target_output = native_output("wrong-target")
    FileUtils.rm_rf(wrong_target_output)
    target_result = compiler.compile(source, wrong_target_output, "x86_64-apple-darwin25.6.0", "debug", true)
    target_result.success?.should be_false
    target_result.diagnostic.not_nil!.code.target_mismatch?.should be_true
    File.exists?(wrong_target_output).should be_false

    root = File.join(native_temp_root, "adamas-native-manifest-drift-#{Process.pid}")
    FileUtils.rm_rf(root)
    manifest_dir = File.join(root, "tools", "native")
    oracle_dir = File.join(root, "tools", "oracle")
    FileUtils.mkdir_p(manifest_dir)
    FileUtils.mkdir_p(oracle_dir)
    File.copy(File.expand_path("../../tools/oracle/oracle-manifest.json", __DIR__), File.join(oracle_dir, "oracle-manifest.json"))
    test_manifest = File.join(manifest_dir, "toolchain-manifest.json")

    wrong_oracle_digest = JSON.parse(File.read(NATIVE_MANIFEST))
    wrong_oracle_digest["oracle_manifest"].as_h["sha256"] = JSON::Any.new("0" * 64)
    File.write(test_manifest, wrong_oracle_digest.to_json)
    oracle_digest_output = File.join(root, "oracle-digest-output")
    oracle_digest_result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(source, oracle_digest_output, NATIVE_TARGET, "debug", true)
    oracle_digest_result.success?.should be_false
    oracle_digest_result.diagnostic.not_nil!.code.toolchain_mismatch?.should be_true
    oracle_digest_result.diagnostic.not_nil!.message.should contain("pinned oracle manifest hash differs")
    File.exists?(oracle_digest_output).should be_false

    drifted_toolchain = JSON.parse(File.read(NATIVE_MANIFEST))
    drifted_toolchain["tools"]["opt"].as_h["sha256"] = JSON::Any.new("0" * 64)
    File.write(test_manifest, drifted_toolchain.to_json)
    drift_output = File.join(root, "tool-hash-output")
    drift_result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(source, drift_output, NATIVE_TARGET, "debug", true)
    drift_result.success?.should be_false
    drift_result.diagnostic.not_nil!.code.toolchain_mismatch?.should be_true
    drift_result.diagnostic.not_nil!.message.should contain("hash differs")
    File.exists?(drift_output).should be_false

    opt_version_drift = JSON.parse(File.read(NATIVE_MANIFEST))
    opt_version_drift["tools"]["opt"].as_h["version_contains"] = JSON::Any.new("adamas-impossible-opt-version-token")
    File.write(test_manifest, opt_version_drift.to_json)
    opt_version_output = File.join(root, "opt-version-output")
    opt_version_result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(source, opt_version_output, NATIVE_TARGET, "debug", true)
    opt_version_result.success?.should be_false
    opt_version_result.diagnostic.not_nil!.code.toolchain_mismatch?.should be_true
    opt_version_result.diagnostic.not_nil!.message.should contain("opt version output differs from the native manifest")
    File.exists?(opt_version_output).should be_false

    llvm_lto_hash_drift = JSON.parse(File.read(NATIVE_MANIFEST))
    llvm_lto_entry = llvm_lto_hash_drift["link_inputs"].as_a.find do |item|
      item["name"].as_s == "LLVM LTO library"
    end.not_nil!
    llvm_lto_entry.as_h["sha256"] = JSON::Any.new("0" * 64)
    File.write(test_manifest, llvm_lto_hash_drift.to_json)
    llvm_lto_hash_output = File.join(root, "llvm-lto-hash-output")
    llvm_lto_hash_result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(source, llvm_lto_hash_output, NATIVE_TARGET, "debug", true)
    llvm_lto_hash_result.success?.should be_false
    llvm_lto_hash_result.diagnostic.not_nil!.code.toolchain_mismatch?.should be_true
    llvm_lto_hash_result.diagnostic.not_nil!.message.should contain("LLVM LTO library hash differs from the native manifest")
    File.exists?(llvm_lto_hash_output).should be_false
    Dir.glob(File.join(root, ".*.adamas-native-#{Process.pid}-*")).should be_empty

    llvm_shared_hash_drift = JSON.parse(File.read(NATIVE_MANIFEST))
    llvm_shared_entry = llvm_shared_hash_drift["link_inputs"].as_a.find do |item|
      item["name"].as_s == "LLVM shared library"
    end.not_nil!
    llvm_shared_entry.as_h["sha256"] = JSON::Any.new("0" * 64)
    File.write(test_manifest, llvm_shared_hash_drift.to_json)
    llvm_shared_hash_output = File.join(root, "llvm-shared-hash-output")
    llvm_shared_hash_result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(source, llvm_shared_hash_output, NATIVE_TARGET, "debug", true)
    llvm_shared_hash_result.success?.should be_false
    llvm_shared_hash_result.diagnostic.not_nil!.code.toolchain_mismatch?.should be_true
    llvm_shared_hash_result.diagnostic.not_nil!.message.should contain("LLVM shared library hash differs from the native manifest")
    File.exists?(llvm_shared_hash_output).should be_false
    Dir.glob(File.join(root, ".*.adamas-native-#{Process.pid}-*")).should be_empty

    tool_linker_version_drift = JSON.parse(File.read(NATIVE_MANIFEST))
    tool_linker_version_drift["tools"]["linker"].as_h["version_contains"] = JSON::Any.new("adamas-impossible-linker-version-token")
    File.write(test_manifest, tool_linker_version_drift.to_json)
    tool_linker_version_output = File.join(root, "tool-linker-version-output")
    tool_linker_version_result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(source, tool_linker_version_output, NATIVE_TARGET, "debug", true)
    tool_linker_version_result.success?.should be_false
    tool_linker_version_result.diagnostic.not_nil!.code.toolchain_mismatch?.should be_true
    tool_linker_version_result.diagnostic.not_nil!.message.should contain("linker version output differs from the native manifest")
    File.exists?(tool_linker_version_output).should be_false
    Dir.glob(File.join(root, ".*.adamas-native-#{Process.pid}-*")).should be_empty

    resolved_linker_version_drift = JSON.parse(File.read(NATIVE_MANIFEST))
    resolved_linker_version_drift["resolved_linker"].as_h["version_contains"] = JSON::Any.new("adamas-impossible-linker-version-token")
    File.write(test_manifest, resolved_linker_version_drift.to_json)
    resolved_linker_version_output = File.join(root, "resolved-linker-version-output")
    resolved_linker_version_result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(source, resolved_linker_version_output, NATIVE_TARGET, "debug", true)
    resolved_linker_version_result.success?.should be_false
    resolved_linker_version_result.diagnostic.not_nil!.code.toolchain_mismatch?.should be_true
    resolved_linker_version_result.diagnostic.not_nil!.message.should contain("resolved linker version differs from the native manifest")
    File.exists?(resolved_linker_version_output).should be_false
    Dir.glob(File.join(root, ".*.adamas-native-#{Process.pid}-*")).should be_empty

    inconsistent_macho = JSON.parse(File.read(NATIVE_MANIFEST))
    inconsistent_macho["mach_o"].as_h["minimum_version"] = JSON::Any.new("26.1")
    File.write(test_manifest, inconsistent_macho.to_json)
    macho_output = File.join(root, "macho-expectation-output")
    macho_result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(source, macho_output, NATIVE_TARGET, "debug", true)
    macho_result.success?.should be_false
    macho_result.diagnostic.not_nil!.code.toolchain_mismatch?.should be_true
    macho_result.diagnostic.not_nil!.message.should contain("Mach-O expectations")
    File.exists?(macho_output).should be_false
    Dir.glob(File.join(root, ".*.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(wrong_target_output) if wrong_target_output
    FileUtils.rm_rf(root) if root
  end

  it "cleans its private stage after a late manifested linker failure" do
    root = File.join(native_temp_root, "adamas-native-fail-#{Process.pid}")
    FileUtils.rm_rf(root)
    manifest_dir = File.join(root, "tools", "native")
    oracle_dir = File.join(root, "tools", "oracle")
    FileUtils.mkdir_p(manifest_dir)
    FileUtils.mkdir_p(oracle_dir)
    original = JSON.parse(File.read(NATIVE_MANIFEST))
    File.copy(File.expand_path("../../tools/oracle/oracle-manifest.json", __DIR__), File.join(oracle_dir, "oracle-manifest.json"))

    failing_clang = File.join(root, "clang-fails-after-version")
    File.write(failing_clang, "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo 'Homebrew clang version 22.1.8'; exit 0; fi\necho 'injected late link failure' >&2\nexit 78\n")
    File.chmod(failing_clang, 0o755)
    clang_tool = original["tools"]["clang"].as_h
    clang_tool["path"] = JSON::Any.new(failing_clang)
    clang_tool["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(failing_clang)))
    test_manifest = File.join(manifest_dir, "toolchain-manifest.json")
    File.write(test_manifest, original.to_json)

    output = File.join(root, "fresh-output")
    result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(
      native_revision("1 + 2", "late-link-failure"), output, NATIVE_TARGET, "debug", true
    )
    result.success?.should be_false
    result.diagnostic.not_nil!.code.backend_failure?.should be_true
    result.diagnostic.not_nil!.message.should contain("injected late link failure")
    File.exists?(output).should be_false
    Dir.glob(File.join(root, ".fresh-output.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "rejects foreign scalar handles and source-spelling mismatches before indexing or publication" do
    revision = native_revision("1", "scalar-validation")
    owner = AdamasV2::ArenaId.create(revision, "test")
    foreign_owner = AdamasV2::ArenaId.create(revision, "test")
    root_ref = AdamasV2::NodeRef.new(owner, 1_i64)
    literal_ref = AdamasV2::NodeRef.new(owner, 0_i64)
    literal = AdamasV2::ScalarNode.new(
      literal_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      1_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef
    )

    foreign_ref = AdamasV2::NodeRef.new(foreign_owner, 0_i64)
    foreign_root = AdamasV2::ScalarNode.new(
      root_ref,
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      nil,
      nil,
      nil,
      [foreign_ref]
    )
    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
      AdamasV2::ScalarTree.new(revision, owner, root_ref, 0_i32, [literal, foreign_root])
    end

    mismatch_revision = native_revision("2", "scalar-spelling-mismatch")
    mismatch_owner = AdamasV2::ArenaId.create(mismatch_revision, "test")
    mismatch_leaf_ref = AdamasV2::NodeRef.new(mismatch_owner, 0_i64)
    mismatch_root_ref = AdamasV2::NodeRef.new(mismatch_owner, 1_i64)
    mismatched_literal = AdamasV2::ScalarNode.new(
      mismatch_leaf_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(mismatch_revision, 0_i64, 1_i64),
      1_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef
    )
    mismatch_root = AdamasV2::ScalarNode.new(
      mismatch_root_ref,
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(mismatch_revision, 0_i64, 1_i64),
      nil,
      nil,
      nil,
      [mismatch_leaf_ref]
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(mismatch_revision, mismatch_owner, mismatch_root_ref, 0_i32, [mismatched_literal, mismatch_root])
    end
  end

  it "rejects a scalar local type vector whose length differs from the local count" do
    revision = native_revision("1", "scalar-local-type-count")
    owner = AdamasV2::ArenaId.create(revision, "test")
    literal_ref = AdamasV2::NodeRef.new(owner, 0_i64)
    root_ref = AdamasV2::NodeRef.new(owner, 1_i64)
    literal = AdamasV2::ScalarNode.new(
      literal_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      1_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef
    )
    root = AdamasV2::ScalarNode.new(
      root_ref,
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      nil,
      nil,
      nil,
      [literal_ref]
    )

    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(
        revision,
        owner,
        root_ref,
        1_i32,
        [literal, root],
        [] of AdamasV2::ScalarValueType
      )
    end
  end

  it "rejects missing operands on explicit unary scalar IR kinds" do
    {
      {"+", AdamasV2::ScalarNodeKind::Positive},
      {"-", AdamasV2::ScalarNodeKind::NegateChecked},
      {"1-2", AdamasV2::ScalarNodeKind::SubtractChecked},
    }.each do |source, kind|
      revision = native_revision(source, "malformed-#{kind}")
      arena = AdamasV2::ArenaId.create(revision, "malformed-scalar")
      bad_ref = AdamasV2::NodeRef.new(arena, 0_i64)
      root_ref = AdamasV2::NodeRef.new(arena, 1_i64)
      span = AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64)
      bad_node = AdamasV2::ScalarNode.new(bad_ref, kind, span, nil, nil, nil, [] of AdamasV2::NodeRef)
      root_node = AdamasV2::ScalarNode.new(root_ref, AdamasV2::ScalarNodeKind::Sequence, span, nil, nil, nil, [bad_ref])

      expect_raises(ArgumentError) do
        AdamasV2::ScalarTree.new(revision, arena, root_ref, 0_i32, [bad_node, root_node])
      end
    end
  end

  it "validates comparison-chain metadata shape, policy compatibility, and copy isolation" do
    revision = native_revision("1 < 2 < 3", "comparison-chain-metadata")

    arena, root_ref, nodes, _ = scalar_chain_components(
      revision,
      ["<"],
      [AdamasV2::CompareMiddlePolicy::ReuseNumber]
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(revision, arena, root_ref, 0_i32, nodes)
    end

    arena, root_ref, nodes, _ = scalar_chain_components(
      revision,
      ["<", "<"],
      [] of AdamasV2::CompareMiddlePolicy
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(revision, arena, root_ref, 0_i32, nodes)
    end

    arena, root_ref, nodes, _ = scalar_chain_components(
      revision,
      ["<", "<"],
      [AdamasV2::CompareMiddlePolicy::ReadLocalAgain]
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(revision, arena, root_ref, 0_i32, nodes)
    end

    operators = ["<", "<"]
    policies = [AdamasV2::CompareMiddlePolicy::ReuseNumber]
    arena, root_ref, nodes, chain_ref = scalar_chain_components(revision, operators, policies)
    operators[0] = "=="
    policies.clear
    chain = nodes[3]
    exposed_operators = chain.comparison_operators
    exposed_policies = chain.comparison_middle_policies
    exposed_operators[0] = "!="
    exposed_policies.clear
    tree = AdamasV2::ScalarTree.new(revision, arena, root_ref, 0_i32, nodes)
    tree.resolve(chain_ref).comparison_operators.should eq(["<", "<"])
    tree.resolve(chain_ref).comparison_middle_policies.should eq([AdamasV2::CompareMiddlePolicy::ReuseNumber])
  end

  it "rejects comparison metadata attached to a non-chain scalar kind" do
    revision = native_revision("1", "comparison-metadata-on-literal")
    arena = AdamasV2::ArenaId.create(revision, "comparison-metadata-on-literal")
    literal_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    root_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    literal = AdamasV2::ScalarNode.new(
      literal_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      1_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef,
      nil,
      ["<", "<"],
      [AdamasV2::CompareMiddlePolicy::ReuseNumber]
    )
    root = AdamasV2::ScalarNode.new(
      root_ref,
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      nil,
      nil,
      nil,
      [literal_ref]
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(revision, arena, root_ref, 0_i32, [literal, root])
    end
  end

  it "rejects signed decimal spellings that the pinned parser will not produce" do
    { {"+01", 1_i32}, {"-01", -1_i32} }.each do |source, value|
      revision = native_revision(source, "noncanonical-signed-literal")
      arena = AdamasV2::ArenaId.create(revision, "noncanonical-literal")
      literal_ref = AdamasV2::NodeRef.new(arena, 0_i64)
      root_ref = AdamasV2::NodeRef.new(arena, 1_i64)
      span = AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64)
      literal = AdamasV2::ScalarNode.new(
        literal_ref,
        AdamasV2::ScalarNodeKind::Int32Literal,
        span,
        value,
        nil,
        nil,
        [] of AdamasV2::NodeRef
      )
      root = AdamasV2::ScalarNode.new(
        root_ref,
        AdamasV2::ScalarNodeKind::Sequence,
        span,
        nil,
        nil,
        nil,
        [literal_ref]
      )

      expect_raises(ArgumentError) do
        AdamasV2::ScalarTree.new(revision, arena, root_ref, 0_i32, [literal, root])
      end
    end
  end

  it "authenticates complete bare decimal Int32 spellings in scalar IR" do
    {
      {"20_000", 0_i64, 6_i64, 20_000_i32},
      {"+1", 0_i64, 2_i64, 1_i32},
      {"1-2", 2_i64, 3_i64, 2_i32},
      {"1--2_000", 2_i64, 8_i64, -2_000_i32},
      {"12_345.to_s", 0_i64, 6_i64, 12_345_i32},
      {"1..12_345", 3_i64, 9_i64, 12_345_i32},
    }.each_with_index do |(source, start_byte, end_byte, value), index|
      tree = native_scalar_tree_for_span(source, "bare-scalar-authentic-#{index}", start_byte, end_byte, value)
      tree.result_type.should eq(AdamasV2::ScalarValueType::Int32)
    end
  end

  it "authenticates source-validated decimal and hexadecimal Int32 spellings in scalar IR" do
    {
      {"7_i32", 0_i64, 5_i64, 7_i32},
      {"2_147_483_647_i32", 0_i64, 17_i64, Int32::MAX},
      {"-2_147_483_648_i32", 0_i64, 18_i64, Int32::MIN},
      {"0x7fff_ffff", 0_i64, 11_i64, Int32::MAX},
      {"-0x8000_0000", 0_i64, 12_i64, Int32::MIN},
      {"0x7fff_ffff_i32", 0_i64, 15_i64, Int32::MAX},
      {"-0x8000_0000_i32", 0_i64, 16_i64, Int32::MIN},
      {"1-2_i32", 2_i64, 7_i64, 2_i32},
    }.each_with_index do |(source, start_byte, end_byte, value), index|
      tree = native_scalar_tree_for_span(source, "typed-scalar-authentic-#{index}", start_byte, end_byte, value)
      tree.result_type.should eq(AdamasV2::ScalarValueType::Int32)
    end
  end

  it "rejects bare decimal scalar prefixes, omitted signs, and mismatched payloads" do
    {
      {"12x", 0_i64, 2_i64, 12_i32},
      {"1.12_345", 2_i64, 8_i64, 12_345_i32},
      {"return +1", 8_i64, 9_i64, 1_i32},
      {"break +1", 7_i64, 8_i64, 1_i32},
      {"next -1", 6_i64, 7_i64, 1_i32},
      {"if +1", 4_i64, 5_i64, 1_i32},
      {"20_000", 0_i64, 6_i64, 19_999_i32},
    }.each_with_index do |(source, start_byte, end_byte, value), index|
      expect_raises(ArgumentError) do
        native_scalar_tree_for_span(source, "bare-scalar-forgery-#{index}", start_byte, end_byte, value)
      end
    end
  end

  it "rejects typed and radix literal prefixes, unsupported widths, and forged ranges in scalar IR" do
    {
      {"7_i32x", 0_i64, 5_i64, 7_i32},
      {"x7_i32", 1_i64, 6_i64, 7_i32},
      {"a0x7_i32", 1_i64, 8_i64, 7_i32},
      {"-7_i32", 1_i64, 6_i64, 7_i32},
      {"0x7fff_ffff_i32tail", 0_i64, 15_i64, Int32::MAX},
      {"1_i64", 0_i64, 5_i64, 1_i32},
      {"1_u32", 0_i64, 5_i64, 1_i32},
      {"1_u8", 0_i64, 4_i64, 1_i32},
      {"0x8000_0000_i32", 0_i64, 15_i64, Int32::MIN},
      {"2_147_483_647_i32", 0_i64, 17_i64, Int32::MAX - 1},
    }.each_with_index do |(source, start_byte, end_byte, value), index|
      expect_raises(ArgumentError) do
        native_scalar_tree_for_span(source, "typed-scalar-forgery-#{index}", start_byte, end_byte, value)
      end
    end
  end

  it "rejects call-attached block wrapper and block roots directly" do
    {
      {"unparenthesized", "@@mutex.synchronize do", AdamasV2::CallForm::Receiver},
      {"parenthesized", "@@mutex.synchronize() do", AdamasV2::CallForm::ReceiverParenthesized},
    }.each do |label, call_source, expected_form|
      source = "class NativeCallBlockLoweringProbe\n  def run\n    result = #{call_source}\n      1\n    end\n  end\nend\n"
      revision = native_revision(source, "call-attached-block-lowering-#{label}")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

      tree = parsed.tree.not_nil!
      class_def = tree.resolve(tree.root)
      nominal_body = tree.resolve(class_def.children.last)
      method_def = tree.resolve(nominal_body.children.first)
      method_body = tree.resolve(method_def.children.last)
      assignment = tree.resolve(method_body.children.first)
      call_with_block = tree.resolve(assignment.children.last)
      call_with_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      call = tree.resolve(call_with_block.children.first)
      call.call_form.should eq(expected_form)
      block = tree.resolve(call_with_block.children.last)
      block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)

      {call_with_block, block}.each do |syntax_root|
        lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
          tree,
          [syntax_root.ref],
          syntax_root.span
        )
        lowered.success?.should be_false
        lowered.tree.should be_nil
        diagnostic = lowered.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.range.should be_a(AdamasV2::SourceSpan)
        diagnostic_span = diagnostic.range.as(AdamasV2::SourceSpan)
        diagnostic_span.validate_for!(revision)
        diagnostic_span.start_byte.should eq(syntax_root.span.start_byte)
        diagnostic_span.end_byte.should eq(syntax_root.span.end_byte)
      end
    end
  end

  it "keeps assignment-owned brace roots outside scalar lowering" do
    {
      {"right-brace", "}", "right_brace?"},
      {"right-bracket", "]", "right_bracket?"},
    }.each do |label, delimiter, predicate|
      source = "class NativeBraceCallBlockLoweringProbe\n  def run\n    @receiver.work() do\n      closing = current_marker(\"#{delimiter}\") { |token| token.kind.#{predicate} }\n    end\n  end\nend\n"
      revision = native_revision(source, "brace-call-block-lowering-#{label}")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

      tree = parsed.tree.not_nil!
      class_def = tree.resolve(tree.root)
      nominal_body = tree.resolve(class_def.children.last)
      method_def = tree.resolve(nominal_body.children.first)
      method_body = tree.resolve(method_def.children.last)
      outer_wrapper = tree.resolve(method_body.children.first)
      outer_block = tree.resolve(outer_wrapper.children.last)
      assignment = tree.resolve(outer_block.children.first)
      inner_wrapper = tree.resolve(assignment.children.last)
      inner_wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      inner_call = tree.resolve(inner_wrapper.children.first)
      inner_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      inner_block = tree.resolve(inner_wrapper.children.last)
      inner_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)

      {inner_wrapper, inner_block}.each do |syntax_root|
        lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
          tree,
          [syntax_root.ref],
          syntax_root.span
        )
        lowered.success?.should be_false
        lowered.tree.should be_nil
        diagnostic = lowered.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.range.should be_a(AdamasV2::SourceSpan)
        diagnostic_span = diagnostic.range.as(AdamasV2::SourceSpan)
        diagnostic_span.validate_for!(revision)
        diagnostic_span.start_byte.should eq(syntax_root.span.start_byte)
        diagnostic_span.end_byte.should eq(syntax_root.span.end_byte)
      end
    end
  end
end
