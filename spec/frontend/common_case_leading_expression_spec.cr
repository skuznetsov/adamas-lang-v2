require "../spec_helper"
require "digest/sha256"

private CASE_PLUS_FIXTURE_ROOT = File.join(__DIR__, "fixtures", "common_case", "leading")

private def case_plus_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-leading-plus", "mem://case-leading-plus/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def case_plus_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def case_plus_assert_expression_attachment!(fixture : String, expected_sha : String, mode : String) : Nil
  source = File.read(File.join(CASE_PLUS_FIXTURE_ROOT, fixture))
  Digest::SHA256.hexdigest(source).should eq(expected_sha), fixture
  result = case_plus_parse(source, fixture)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{fixture}: #{result.issue.try(&.message)}"
  result.issue.should be_nil
  tree = result.tree.not_nil!
  case_start = source.index("case").not_nil!.to_i64
  case_end_start = if mode == "parenthesized"
                     source.index("end)").not_nil!.to_i64
                   else
                     source.index("end + 1").not_nil!.to_i64
                   end
  expression_start = mode == "parenthesized" ? case_start - 1 : case_start
  expression_end = if mode == "parenthesized"
                     source.index("+ 1", case_end_start).not_nil!.to_i64 + "+ 1".bytesize.to_i64
                   else
                     case_end_start + "end + 1".bytesize.to_i64
                   end
  plus_nodes = tree.nodes.select do |node|
    node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+" &&
      node.span.start_byte == expression_start && node.span.end_byte == expression_end
  end
  plus_nodes.size.should eq(1), fixture
  plus = plus_nodes.first
  plus.children.size.should eq(2), fixture
  case_plus_text(result, plus.span).should eq(source.byte_slice(expression_start.to_i, (expression_end - expression_start).to_i)), fixture
  case_plus_text(result, plus.name_span.not_nil!).should eq("+"), fixture

  left = tree.resolve(plus.children[0])
  if mode == "parenthesized"
    left.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen), fixture
    left.children.size.should eq(1), fixture
    left = tree.resolve(left.children.first)
  end
  left.kind.should eq(AdamasV2::SyntaxNodeKind::Case), fixture
  case_plus_text(result, left.span).should eq(source.byte_slice(case_start.to_i, (case_end_start + "end".bytesize.to_i64 - case_start).to_i)), fixture
  left.end_span.should_not be_nil, fixture
  case_plus_text(result, left.end_span.not_nil!).should eq("end"), fixture
  left.children.should_not be_empty, fixture
  subject = tree.resolve(left.children.first)
  subject.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), fixture
  subject.value.should eq("1"), fixture
  right = tree.resolve(plus.children[1])
  right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), fixture
  right.value.should eq("1"), fixture
  case_plus_text(result, right.span).should eq("1"), fixture

  if fixture == "01-top-level-case-plus.cr" || fixture == "03-parenthesized-case-plus.cr"
    tree.resolve(tree.root).ref.should eq(plus.ref), fixture
  else
    body = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::MethodBody && node.children.includes?(plus.ref)
    end
    body.should_not be_nil, fixture
  end
end

describe "statement-leading Case expression composition" do
  it "parses file-leading Case followed by addition as one operator expression" do
    case_plus_assert_expression_attachment!("01-top-level-case-plus.cr", "0aa5b1e53896e450f21cba6dbf69b962616fdfdfe51f3cf5588c6e444daad0f7", "direct")
  end

  it "parses method-leading Case followed by addition as one operator expression" do
    case_plus_assert_expression_attachment!("02-nominal-method-case-plus.cr", "f92e62521c05b6810d3efbe593bfb81aeaa87724507bc8d8295f08527dcf7ab1", "direct")
  end

  it "preserves parenthesized Case followed by addition as an expression control" do
    case_plus_assert_expression_attachment!("03-parenthesized-case-plus.cr", "f901d760624ad34bad30e5c08375aaf2ccabeafa0adc9fa001bddce812534eec", "parenthesized")
  end
end
