require "file_utils"
require "spec"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private COMMON_OP_ASSIGNMENT_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private COMMON_OP_ASSIGNMENT_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def common_op_assignment_native_guard_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("compound-native-guard", "mem://compound-native-guard/#{label}", "root"),
    source.to_slice
  )
end

private def common_op_assignment_native_guard_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  span.validate_for!(revision)
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_op_assignment_native_guard_cases : Array(Tuple(String, String, String))
  [
    {"//=", "//", "counter = 8\ncounter //= 2\n"},
    {"**=", "**", "counter = 2\ncounter **= 3\n"},
    {"<<=", "<<", "counter = 2\ncounter <<= 1\n"},
    {">>=", ">>", "counter = 8\ncounter >>= 1\n"},
    {"||=", "||", "ready = false\nready ||= true\n"},
    {"&&=", "&&", "ready = true\nready &&= false\n"},
    {"&+=", "&+", "counter = 1\ncounter &+= 2\n"},
    {"&-=", "&-", "counter = 3\ncounter &-= 1\n"},
    {"&*=", "&*", "counter = 2\ncounter &*= 3\n"},
    {"/=", "/", "counter = 8\ncounter /= 2\n"},
    {"%=", "%", "counter = 8\ncounter %= 3\n"},
    {"|=", "|", "counter = 0\ncounter |= 1\n"},
    {"&=", "&", "counter = 3\ncounter &= 1\n"},
    {"^=", "^", "counter = 3\ncounter ^= 1\n"},
  ]
end

private def common_op_assignment_native_guard_output_root(label : String) : String
  temporary = ENV["TMPDIR"]? || "/private/tmp"
  File.join(temporary, "adamas-native-compound-assignment-#{Process.pid}-#{label}")
end

describe "native scalar compound-assignment boundary" do
  it "parses newly admitted operators but refuses them before scalar program publication" do
    common_op_assignment_native_guard_cases.each_with_index do |(spelling, stem, source), index|
      revision = common_op_assignment_native_guard_revision(source, "lowerer-#{index}")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      parsed.issue.should be_nil
      tree = parsed.tree.not_nil!
      writes = tree.nodes.select(&.kind.op_assign?)
      writes.size.should eq(1), spelling
      write = writes.first
      write.name.should eq(stem)
      common_op_assignment_native_guard_text(revision, write.span).should contain(spelling)
      operator_span = write.name_span.not_nil!
      common_op_assignment_native_guard_text(revision, operator_span).should eq(spelling)
      target = tree.resolve(write.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)

      lowered = AdamasV2::ScalarProgramLowerer.new(revision, tree, parse_result: parsed).lower
      lowered.program.should be_nil, spelling
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), spelling
      diagnostic.message.should eq("compound operator is outside the scalar slice"), spelling
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
      refused_span.validate_for!(revision)
      refused_span.start_byte.should eq(write.span.start_byte)
      refused_span.end_byte.should eq(write.span.end_byte)
    end
  end

  it "keeps non-scalar operators out of NativeSliceCompiler output and staging" do
    output_root = common_op_assignment_native_guard_output_root("refusal")
    output_root_owned = false
    Dir.mkdir(output_root)
    output_root_owned = true

    common_op_assignment_native_guard_cases.each_with_index do |(spelling, stem, source), index|
      revision = common_op_assignment_native_guard_revision(source, "native-#{index}")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      write = parsed.tree.not_nil!.nodes.find(&.kind.op_assign?).not_nil!
      write.name.should eq(stem)
      operator_span = write.name_span.not_nil!
      common_op_assignment_native_guard_text(revision, operator_span).should eq(spelling)

      output = File.join(output_root, "output-#{index}")
      File.exists?(output).should be_false
      # This refusal is returned before NativeToolchain#verify!, staging, or backend emission.
      result = AdamasV2::NativeSliceCompiler.new(COMMON_OP_ASSIGNMENT_NATIVE_MANIFEST).compile(
        revision,
        output,
        COMMON_OP_ASSIGNMENT_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false, spelling
      result.executable_path.should be_nil, spelling
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), spelling
      diagnostic.message.should eq("compound operator is outside the scalar slice"), spelling
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
      refused_span.validate_for!(revision)
      refused_span.start_byte.should eq(write.span.start_byte), spelling
      refused_span.end_byte.should eq(write.span.end_byte), spelling
      File.exists?(output).should be_false, spelling
      Dir.glob(File.join(output_root, ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
    end

    Dir.children(output_root).should be_empty
  ensure
    if directory = output_root
      FileUtils.rm_rf(directory) if output_root_owned && File.exists?(directory)
    end
  end

  it "refuses a receiver property OpAssign before native output or staging" do
    output_root = common_op_assignment_native_guard_output_root("receiver-property-refusal")
    output_root_owned = false
    Dir.mkdir(output_root)
    output_root_owned = true

    source = "factory().depth += helper()\n"
    revision = common_op_assignment_native_guard_revision(source, "receiver-property")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    write = tree.nodes.find(&.kind.op_assign?).not_nil!
    target = tree.resolve(write.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    target.call_form.should eq(AdamasV2::CallForm::Receiver)
    rhs = tree.resolve(write.children.last)
    rhs.kind.call?.should be_true
    rhs.name.should eq("helper")

    output = File.join(output_root, "output")
    result = AdamasV2::NativeSliceCompiler.new(COMMON_OP_ASSIGNMENT_NATIVE_MANIFEST).compile(
      revision,
      output,
      COMMON_OP_ASSIGNMENT_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("syntax node is outside the scalar slice")
    refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
    refused_span.validate_for!(revision)
    refused_span.start_byte.should eq(write.span.start_byte)
    refused_span.end_byte.should eq(write.span.end_byte)
    File.exists?(output).should be_false
    Dir.glob(File.join(output_root, ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
    Dir.children(output_root).should be_empty
  ensure
    if directory = output_root
      FileUtils.rm_rf(directory) if output_root_owned && File.exists?(directory)
    end
  end
end
