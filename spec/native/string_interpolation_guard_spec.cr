require "spec"
require "../../src/adamas_v2"

private def expect_native_string_refusal(
  source : String,
  label : String,
  expected_kind : AdamasV2::SyntaxNodeKind,
) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("string-native-guard", "mem://string-native-guard/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  syntax = tree.resolve(tree.root)
  syntax.kind.should eq(expected_kind)

  scalar = AdamasV2::ScalarLowerer.new(revision).lower(tree)
  scalar.success?.should be_false
  scalar.tree.should be_nil
  scalar_diagnostic = scalar.diagnostic.not_nil!
  scalar_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  scalar_diagnostic.range.should be_a(AdamasV2::SourceSpan)
  scalar_span = scalar_diagnostic.range.as(AdamasV2::SourceSpan)
  scalar_span.validate_for!(revision)
  scalar_span.start_byte.should eq(syntax.span.start_byte)
  scalar_span.end_byte.should eq(syntax.span.end_byte)

  program = AdamasV2::ScalarProgramLowerer.new(revision, tree, parse_result: parsed).lower
  program.success?.should be_false
  program.program.should be_nil
  program_diagnostic = program.diagnostic.not_nil!
  program_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  program_diagnostic.range.should be_a(AdamasV2::SourceSpan)
  program_span = program_diagnostic.range.as(AdamasV2::SourceSpan)
  program_span.validate_for!(revision)
  program_span.start_byte.should eq(syntax.span.start_byte)
  program_span.end_byte.should eq(syntax.span.end_byte)
end

describe "string interpolation native lowering guard" do
  it "refuses a plain escaped string before constructing scalar IR" do
    expect_native_string_refusal(
      "\"plain\\ntext\"\n",
      "escaped",
      AdamasV2::SyntaxNodeKind::StringLiteral
    )
  end

  it "refuses an interpolated string before constructing scalar IR" do
    marker = "#" + "{"
    source = "\"prefix " + marker + "name} suffix\"\n"
    expect_native_string_refusal(
      source,
      "interpolated",
      AdamasV2::SyntaxNodeKind::InterpolatedString
    )
  end
end
