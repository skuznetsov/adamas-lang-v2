require "spec"
require "file_utils"
require "../../src/adamas_v2"

private MULTI_ASSIGNMENT_NATIVE_MANIFEST = File.expand_path("../../tools/native/toolchain-manifest.json", __DIR__)
private MULTI_ASSIGNMENT_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def multi_assignment_guard_expect_unsupported(source : String, label : String) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multi-assignment-native-guard", "mem://multi-assignment/native/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
  parsed.issue.should be_nil
  tree = parsed.tree.not_nil!
  assignments = tree.nodes.select(&.kind.multi_assign?)
  assignments.size.should eq(1)
  assignment = assignments.first

  lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
    tree,
    [assignment.ref],
    assignment.span
  )
  lowered.success?.should be_false
  lowered.tree.should be_nil
  diagnostic = lowered.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  diagnostic.message.should eq("syntax node is outside the scalar slice")
  diagnostic.range.should be_a(AdamasV2::SourceSpan)
  range = diagnostic.range.as(AdamasV2::SourceSpan)
  range.validate_for!(revision)
  range.start_byte.should eq(assignment.span.start_byte)
  range.end_byte.should eq(assignment.span.end_byte)
end

private def multi_assignment_guard_expect_public_compile_unsupported(source : String, label : String) : Nil
  parent = File.join(ENV.fetch("TMPDIR", "/private/tmp"), "adamas-multi-assignment-#{Process.pid}-#{label}")
  parent_owned = false
  Dir.mkdir(parent, 0o700)
  parent_owned = true
  output = File.join(parent, "output")
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multi-assignment-native-guard", "mem://multi-assignment/native/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail

  result = AdamasV2::NativeSliceCompiler.new(MULTI_ASSIGNMENT_NATIVE_MANIFEST).compile(
    revision,
    output,
    MULTI_ASSIGNMENT_NATIVE_TARGET,
    "debug",
    true
  )
  result.success?.should be_false
  result.executable_path.should be_nil
  diagnostic = result.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  diagnostic.message.should eq("syntax node is outside the scalar slice")
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(parent, ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
ensure
  FileUtils.rm_rf(parent.not_nil!) if parent_owned
end

describe AdamasV2::ScalarLowerer do
  it "refuses a syntax-complete root multi-assignment without producing scalar IR" do
    multi_assignment_guard_expect_unsupported(
      "a, b = a, b\nconsume a, b\n",
      "root"
    )
  end

  it "refuses a root multi-assignment through the public compiler before creating output" do
    multi_assignment_guard_expect_public_compile_unsupported(
      "a, b = a, b\nconsume a, b\n",
      "public-root"
    )
  end

  it "refuses a syntax-complete nominal method multi-assignment without producing scalar IR" do
    multi_assignment_guard_expect_unsupported(
      "class C\n def m\n a, b = a, b\n consume a, b\n end\nend\n",
      "nominal-method"
    )
  end

  it "refuses a syntax-complete visibility method multi-assignment without producing scalar IR" do
    multi_assignment_guard_expect_unsupported(
      "class C\n private def m\n a, b = a, b\n consume a, b\n end\nend\n",
      "visibility-method"
    )
  end

  it "refuses mixed local and instance-variable targets in each target order without scalar IR" do
    {
      {"local-then-instance", "class C\n def m\n a, @b = 1, 2\n consume a\n end\nend\n"},
      {"instance-then-local", "class C\n def m\n @a, b = 1, 2\n consume b\n end\nend\n"},
      {"locals-around-instance", "class C\n def m\n a, @b, c = 1, 2, 3\n consume a, c\n end\nend\n"},
    }.each do |label, source|
      multi_assignment_guard_expect_unsupported(source, label)
    end
  end

  it "refuses a root mixed local and instance-variable assignment before creating output" do
    multi_assignment_guard_expect_public_compile_unsupported(
      "a, @b = 1, 2\nconsume a\n",
      "public-root-mixed"
    )
  end
end
