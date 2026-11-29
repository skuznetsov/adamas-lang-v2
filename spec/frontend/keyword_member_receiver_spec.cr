require "../spec_helper"

private KEYWORD_MEMBER_V2_ORDINARY_WORDS = [
  "abstract",
  "alias",
  "alignof",
  "annotation",
  "asm",
  "begin",
  "break",
  "case",
  "class",
  "def",
  "do",
  "else",
  "elsif",
  "end",
  "ensure",
  "enum",
  "extend",
  "false",
  "for",
  "fun",
  "if",
  "in",
  "include",
  "instance_alignof",
  "instance_sizeof",
  "lib",
  "macro",
  "module",
  "next",
  "nil",
  "of",
  "offsetof",
  "out",
  "pointerof",
  "private",
  "protected",
  "require",
  "rescue",
  "return",
  "select",
  "self",
  "sizeof",
  "struct",
  "super",
  "then",
  "true",
  "type",
  "typeof",
  "uninitialized",
  "union",
  "unless",
  "until",
  "verbatim",
  "when",
  "while",
  "with",
  "yield",
]

private def keyword_member_v2_source(label : String, body : String) : String
  "class KeywordMemberReceiverProbe\n  def self.probe_#{label}(receiver : KeywordMemberReceiverProbe) : KeywordMemberReceiverProbe\n    #{body}\n  end\nend\n"
end

private def keyword_member_v2_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("keyword-member-v2-probe", "mem://keyword-member-v2/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def keyword_member_v2_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

module AdamasV2
  class KeywordMemberDirectSelfOwnerProbe
    def self.valid?(tree : SyntaxTree, method_ref : NodeRef) : Bool
      nodes = tree.nodes
      parents = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |node, parent|
        node.children.each { |child| parents[child.index.to_i32] = parent.to_i32 }
      end

      DirectSelfNominalMethodOwnerValidator.new(nodes, SyntaxSourceLayout.new(tree.revision))
        .valid?(method_ref.index.to_i32, parents)
    end
  end
end

# Collect every row's discrepancy so one blocked keyword does not hide the rest
# of the 57-member inventory from a RED result.
private def keyword_member_v2_call_issues(
  source : String,
  body : String,
  member : String,
  label : String,
  call_form : AdamasV2::CallForm = AdamasV2::CallForm::Receiver,
) : Array(String)
  result = keyword_member_v2_parse(source, label)
  unless result.status == AdamasV2::ParseStatus::Complete
    return ["#{label}: expected Complete, got #{result.status}: #{result.issue.try(&.message)}"]
  end

  tree = result.tree.not_nil!
  calls = tree.nodes.select { |node| node.kind.call? && node.name == member }
  return ["#{label}: expected one Call named #{member.inspect}, got #{calls.size}"] unless calls.size == 1

  call = calls.first
  issues = [] of String
  issues << "#{label}: CallForm was #{call.call_form.inspect}" unless call.call_form == call_form
  issues << "#{label}: expected receiver-only child, got #{call.children.size} children" unless call.children.size == 1
  if call.children.size == 1
    receiver = tree.resolve(call.children.first)
    issues << "#{label}: first child was #{receiver.kind}, name #{receiver.name.inspect}" unless receiver.kind == AdamasV2::SyntaxNodeKind::Var && receiver.name == "receiver"
    issues << "#{label}: receiver span did not select receiver" unless keyword_member_v2_text(tree, receiver.span) == "receiver"
  end

  name_span = call.name_span
  unless name_span
    issues << "#{label}: Call has no source-owned name_span"
    return issues
  end

  body_start = source.index(body).not_nil!.to_i64
  expected_name_start = body_start + body.index(member).not_nil!.to_i64
  issues << "#{label}: name_span bytes did not select #{member.inspect}" unless keyword_member_v2_text(tree, name_span) == member
  issues << "#{label}: name_span start was #{name_span.start_byte}, expected #{expected_name_start}" unless name_span.start_byte == expected_name_start
  issues << "#{label}: name_span end did not match member byte length" unless name_span.end_byte == expected_name_start + member.bytesize.to_i64
  issues << "#{label}: Call span did not preserve exact receiver expression" unless keyword_member_v2_text(tree, call.span) == body
  issues << "#{label}: Call span start did not remain receiver-owned" unless call.span.start_byte == body_start
  issues << "#{label}: Call span end did not include the complete expression" unless call.span.end_byte == body_start + body.bytesize.to_i64
  issues
end

describe "contextual keyword receiver members" do
  it "adopts every current non-special Lexer keyword only in receiver-member position" do
    protected_suffixes = {"as", "as?", "is_a?", "responds_to?", "nil?"}
    ordinary_lexer_keywords = [] of String
    AdamasV2::Lexer::KEYWORDS.each do |keyword|
      ordinary_lexer_keywords << keyword unless protected_suffixes.includes?(keyword)
    end
    KEYWORD_MEMBER_V2_ORDINARY_WORDS.should eq(ordinary_lexer_keywords)
    KEYWORD_MEMBER_V2_ORDINARY_WORDS.size.should eq(57)
    discrepancies = [] of String
    KEYWORD_MEMBER_V2_ORDINARY_WORDS.each do |member|
      source = keyword_member_v2_source("ordinary_#{member}", "receiver.#{member}")
      discrepancies.concat(keyword_member_v2_call_issues(source, "receiver.#{member}", member, "ordinary_#{member}"))
    end
    discrepancies.should be_empty, discrepancies.join("\n")
  end

  it "keeps ordinary, parenthesized, keyword-parenthesized, and dot-trivia controls source-owned" do
    controls = [
      {"identifier_implicit", "receiver.selector", "selector", AdamasV2::CallForm::Receiver},
      {"identifier_parenthesized", "receiver.selector()", "selector", AdamasV2::CallForm::ReceiverParenthesized},
      {"keyword_parenthesized", "receiver.private()", "private", AdamasV2::CallForm::ReceiverParenthesized},
      {"keyword_dot_trivia", "receiver . select", "select", AdamasV2::CallForm::Receiver},
    ]
    discrepancies = [] of String
    controls.each do |control|
      label = control[0]
      body = control[1]
      member = control[2]
      form = control[3]
      source = keyword_member_v2_source(label, body)
      discrepancies.concat(keyword_member_v2_call_issues(source, body, member, label, form))
    end
    discrepancies.should be_empty, discrepancies.join("\n")
  end

  it "does not leak member-position admission into bare keyword dispatch" do
    bare_select = "class KeywordMemberReceiverProbe\n  def self.bare_select(receiver : KeywordMemberReceiverProbe) : KeywordMemberReceiverProbe\n    select\n    when true\n      receiver\n    end\n  end\nend\n"
    bare_return = "class KeywordMemberReceiverProbe\n  def self.bare_return(receiver : KeywordMemberReceiverProbe) : KeywordMemberReceiverProbe\n    return receiver\n  end\nend\n"

    select_result = keyword_member_v2_parse(bare_select, "bare_select")
    select_result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    select_result.tree.should be_nil
    select_result.root.should be_nil
    select_issue = select_result.issue.not_nil!
    select_issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    select_issue.message.should eq("keyword expression is outside the method expression slice")
    select_start = bare_select.index("select\n").not_nil!.to_i64
    select_issue.range.start_byte.should eq(select_start)
    select_issue.range.end_byte.should eq(select_start + "select".bytesize.to_i64)
    String.new(bare_select.to_slice[select_issue.range.start_byte.to_i...select_issue.range.end_byte.to_i]).should eq("select")

    return_result = keyword_member_v2_parse(bare_return, "bare_return")
    return_result.status.should eq(AdamasV2::ParseStatus::Complete), return_result.issue.try(&.message)
    return_result.issue.should be_nil
    return_tree = return_result.tree.not_nil!
    return_nodes = return_tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::Return }
    return_nodes.size.should eq(1)
    return_tree.nodes.any? { |node| node.kind.call? && node.name == "return" }.should be_false
  end

  it "preserves dedicated special suffix paths and keeps suffix syntax lanes distinct" do
    as_cast = keyword_member_v2_parse(keyword_member_v2_source("special_as", "receiver.as(KeywordMemberReceiverProbe)"), "special_as")
    as_cast.status.should eq(AdamasV2::ParseStatus::Complete), as_cast.issue.try(&.message)
    as_cast_tree = as_cast.tree.not_nil!
    as_cast_nodes = as_cast_tree.nodes.select { |node| node.kind.to_s == "Cast" }
    as_cast_nodes.size.should eq(1)
    as_cast_node = as_cast_nodes.first
    as_cast_node.children.size.should eq(2)
    as_cast_node.name.should be_nil
    as_cast_node.name_span.should be_nil
    as_cast_node.call_form.should be_nil
    as_cast_receiver = as_cast_tree.resolve(as_cast_node.children.first)
    as_cast_target = as_cast_tree.resolve(as_cast_node.children.last)
    as_cast_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    keyword_member_v2_text(as_cast_tree, as_cast_receiver.span).should eq("receiver")
    keyword_member_v2_text(as_cast_tree, as_cast_target.span).should eq("KeywordMemberReceiverProbe")
    as_cast_tree.nodes.any? { |node| node.kind.call? && node.name == "as" }.should be_false

    as_question = keyword_member_v2_parse(keyword_member_v2_source("special_as_question", "receiver.as?(KeywordMemberReceiverProbe)"), "special_as_question")
    as_question.status.should eq(AdamasV2::ParseStatus::Complete), as_question.issue.try(&.message)
    as_question_tree = as_question.tree.not_nil!
    as_question_nodes = as_question_tree.nodes.select(&.kind.nilable_cast?)
    as_question_nodes.size.should eq(1)
    as_question_nodes.first.name.should be_nil
    as_question_nodes.first.name_span.should be_nil
    as_question_nodes.first.call_form.should be_nil
    as_question_tree.nodes.any? { |node| node.kind.call? && node.name == "as?" }.should be_false

    nil_question = keyword_member_v2_parse(keyword_member_v2_source("special_nil_question", "receiver.nil?"), "special_nil_question")
    nil_question.status.should eq(AdamasV2::ParseStatus::Complete), nil_question.issue.try(&.message)
    nil_question_tree = nil_question.tree.not_nil!
    nil_question_nodes = nil_question_tree.nodes.select(&.kind.nil_predicate?)
    nil_question_nodes.size.should eq(1)
    nil_question_tree.nodes.any? { |node| node.kind.call? && node.name == "nil?" }.should be_false

    responds_to_member = keyword_member_v2_parse(
      keyword_member_v2_source("special_responds_to_question", "receiver.responds_to?(:to_s)"),
      "special_responds_to_question"
    )
    responds_to_member.status.should eq(AdamasV2::ParseStatus::Complete), responds_to_member.issue.try(&.message)
    responds_to_tree = responds_to_member.tree.not_nil!
    predicates = responds_to_tree.nodes.select(&.kind.responds_to_predicate?)
    predicates.size.should eq(1)
    keyword_member_v2_text(responds_to_tree, predicates.first.span).should eq("receiver.responds_to?(:to_s)")
    responds_to_tree.nodes.any? { |node| node.kind.call? && node.name == "responds_to?" }.should be_false
  end

  it "admits source-authenticated IsA in a direct typed self method" do
    source = "class KeywordMemberReceiverProbe\n  def self.special_is_a_question(receiver : KeywordMemberReceiverProbe) : Bool\n    receiver.is_a?(Int32)\n  end\nend\n"
    result = keyword_member_v2_parse(source, "special_is_a_question")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    predicates = tree.nodes.select(&.kind.is_a_predicate?)
    predicates.size.should eq(1)
    tree.nodes.any? { |node| node.kind.call? && node.name == "is_a?" }.should be_false
    predicate = predicates.first
    predicate.children.size.should eq(2)
    receiver = tree.resolve(predicate.children[0])
    type = tree.resolve(predicate.children[1])
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    keyword_member_v2_text(tree, receiver.span).should eq("receiver")
    keyword_member_v2_text(tree, type.span).should eq("Int32")
    keyword_member_v2_text(tree, predicate.span).should eq("receiver.is_a?(Int32)")

    method = tree.nodes.find do |node|
      node.kind.method_def? && node.name == "special_is_a_question"
    end.not_nil!
    tree.resolve(method.children[0]).kind.method_self_receiver?.should be_true
    AdamasV2::KeywordMemberDirectSelfOwnerProbe.valid?(tree, method.ref).should be_true
  end
end
