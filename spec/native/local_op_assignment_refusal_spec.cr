require "spec"
require "file_utils"
require "file/tempfile"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private def local_op_assignment_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("local-op-assignment-native-guard", "mem://local-op-assignment-native/#{label}", "root"),
    source.to_slice
  )
end

describe AdamasV2::ScalarLowerer do
  it "refuses a syntax-complete compound assignment without a native slot" do
    {
      {"+=", "+", "plus"},
      {"-=", "-", "minus"},
      {"*=", "*", "multiply"},
    }.each do |operator, stem, label|
      source = "def update() : Int32\n  counter = 1\n  counter #{operator} 2\nend\n"
      revision = local_op_assignment_native_revision(source, label)
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

      tree = parsed.tree.not_nil!
      assignment = tree.nodes.find { |node| node.kind.op_assign? && node.name == stem }.not_nil!
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("counter")

      lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("compound assignment requires an initialized scalar local")
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.validate_for!(revision)
      range.start_byte.should eq(target.span.start_byte)
      range.end_byte.should eq(target.span.end_byte)
    end
  end

  it "rejects an uninitialized target before visiting an unsupported compound RHS" do
    {
      {"+=", "+", "plus"},
      {"-=", "-", "minus"},
      {"*=", "*", "multiply"},
    }.each do |operator, stem, label|
      source = "def update() : Int32\n  counter = 1\n  counter #{operator} (counter += \"not scalar\")\nend\n"
      revision = local_op_assignment_native_revision(source, label)
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

      tree = parsed.tree.not_nil!
      assignments = tree.nodes.select(&.kind.op_assign?)
      assignments.size.should eq(2)
      assignment = assignments.min_by(&.span.start_byte)
      nested_assignment = assignments.max_by(&.span.start_byte)
      assignment.name.should eq(stem)
      nested_assignment.name.should eq("+")
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("counter")
      nested_target = tree.resolve(nested_assignment.children.first)
      nested_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      nested_target.name.should eq("counter")
      grouped_rhs = tree.resolve(assignment.children.last)
      grouped_rhs.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
      tree.resolve(grouped_rhs.children.first).ref.should eq(nested_assignment.ref)
      invalid_rhs = tree.resolve(nested_assignment.children.last)
      invalid_rhs.kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
      invalid_start = source.index("\"not scalar\"").not_nil!.to_i64
      invalid_rhs.span.start_byte.should eq(invalid_start)
      invalid_rhs.span.end_byte.should eq(invalid_start + "\"not scalar\"".bytesize.to_i64)

      # Omitting the initializer from roots tests the outer target check: if
      # lowering visits the nested unsupported RHS first, its distinct target
      # offset replaces the required outer-target diagnostic.
      lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("compound assignment requires an initialized scalar local")
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.validate_for!(revision)
      range.start_byte.should eq(target.span.start_byte)
      range.end_byte.should eq(target.span.end_byte)
    end
  end

  it "reaches an unsupported RHS after lowering an earlier initialized local" do
    {
      {"+=", "+", "plus"},
      {"-=", "-", "minus"},
      {"*=", "*", "multiply"},
    }.each do |operator, stem, label|
      source = "def update() : Int32\n  counter = 1\n  counter #{operator} \"not scalar\"\nend\n"
      revision = local_op_assignment_native_revision(source, label)
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

      tree = parsed.tree.not_nil!
      assignment = tree.nodes.find { |node| node.kind.op_assign? && node.name == stem }.not_nil!
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("counter")
      initializer = tree.nodes.find do |node|
        node.kind.assign? && node.span.end_byte < assignment.span.start_byte
      end.not_nil!
      initializer.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      initializer.span.end_byte.should be < assignment.span.start_byte

      lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
        tree,
        [initializer.ref, assignment.ref],
        tree.resolve(tree.root).span
      )
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("syntax node is outside the scalar slice")
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.validate_for!(revision)
      rhs = "\"not scalar\""
      rhs_start = source.index(rhs).not_nil!.to_i64
      range.start_byte.should eq(rhs_start)
      range.end_byte.should eq(rhs_start + rhs.bytesize.to_i64)
    end
  end
end

private LOCAL_OP_REFUSAL_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private LOCAL_OP_REFUSAL_TARGET   = "aarch64-apple-darwin25.6.0"

private def local_op_refusal_output : String
  root = File.tempname(prefix: "adamas-local-op-refusal-#{Process.pid}-", suffix: nil)
  Dir.mkdir(root)
  output = File.join(root, "artifact")
  raise ArgumentError.new("owned refusal output path unexpectedly exists") if File.exists?(output) || File.symlink?(output)
  output
end

describe AdamasV2::NativeSliceCompiler do
  it "refuses a bound Bool compound update before publishing output or staging" do
    source = "flag = true\nflag += 1\n"
    output = local_op_refusal_output
    File.exists?(output).should be_false
    revision = local_op_assignment_native_revision(source, "bool-compile-refusal-no-artifact")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    result = AdamasV2::NativeSliceCompiler.new(LOCAL_OP_REFUSAL_MANIFEST).compile(
      revision, output, LOCAL_OP_REFUSAL_TARGET, "debug", true
    )
    result.success?.should be_false
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(File.dirname(output)) if output
  end
end
